using System;
using System.Collections.Generic;
using System.Net;
using System.Net.Http;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;

namespace Sahavola.Backend
{
    public sealed class BackendException : Exception
    {
        public BackendException(HttpStatusCode status, string message) : base(message)
        {
            Status = status;
        }

        public HttpStatusCode Status { get; }
    }

    public sealed record BackendSession(string AccessToken, string UserId);

    public sealed record ActiviteDto(
        string Id,
        string Titre,
        int Jour,
        string HeureDebut,
        string HeureFin,
        int Points,
        string Code,
        string Statut,
        string TexteCode);

    public sealed record ActiviteCreee(string Id, string Code, string TexteCode);

    public sealed record ProgressionDto(string Statut, int EssaisUtilises, DateTimeOffset? DelaiFin, int PointsAttribues);

    public sealed record ResultatReponse(string Issue, ProgressionDto Progression);

    public sealed record ProfilDto(string Id, string Role, string NomAffiche, bool Actif);

    public sealed class SupabaseClient : IDisposable
    {
        private static readonly JsonSerializerOptions JsonOptions = new() { PropertyNameCaseInsensitive = true };

        private readonly HttpClient _http;
        private readonly string _baseUrl;
        private readonly string _cleAnon;

        public SupabaseClient(string url, string cleAnon, HttpMessageHandler? gestionnaire = null)
        {
            if (string.IsNullOrWhiteSpace(url)) throw new ArgumentException("URL Supabase requise", nameof(url));
            if (string.IsNullOrWhiteSpace(cleAnon)) throw new ArgumentException("Clé anon requise", nameof(cleAnon));

            _baseUrl = url.TrimEnd('/');
            _cleAnon = cleAnon;
            _http = gestionnaire is null ? new HttpClient() : new HttpClient(gestionnaire);
            _http.Timeout = TimeSpan.FromSeconds(15);
        }

        public BackendSession? Session { get; private set; }

        public async Task<BackendSession> SeConnecterAsync(string email, string motDePasse, CancellationToken ct = default)
        {
            var corps = JsonSerializer.Serialize(new { email, password = motDePasse });
            using var requete = new HttpRequestMessage(HttpMethod.Post, $"{_baseUrl}/auth/v1/token?grant_type=password")
            {
                Content = new StringContent(corps, Encoding.UTF8, "application/json"),
            };
            requete.Headers.Add("apikey", _cleAnon);

            using var doc = JsonDocument.Parse(await EnvoyerAsync(requete, ct));
            var racine = doc.RootElement;
            var jeton = racine.GetProperty("access_token").GetString()
                ?? throw new BackendException(HttpStatusCode.Unauthorized, "Connexion refusée");
            var idUtilisateur = racine.GetProperty("user").GetProperty("id").GetString() ?? "";

            Session = new BackendSession(jeton, idUtilisateur);
            return Session;
        }

        public void SeDeconnecter() => Session = null;

        public async Task<ActiviteCreee> CreerActiviteAsync(
            string campagneId,
            string titre,
            int jour,
            string heureDebut,
            string heureFin,
            int points,
            string code,
            string texteClair,
            int? decalage = null,
            string? cle = null,
            bool navale = false,
            CancellationToken ct = default)
        {
            var corps = JsonSerializer.Serialize(new
            {
                campaign_id = campagneId,
                title = titre,
                day = jour,
                slot_start = heureDebut,
                slot_end = heureFin,
                points,
                cipher = new { kind = code, shift = decalage, key = cle, naval = navale },
                plain_text = texteClair,
            });

            using var requete = RequeteAuthentifiee(HttpMethod.Post, "/functions/v1/create-activity", corps);
            using var doc = JsonDocument.Parse(await EnvoyerAsync(requete, ct));
            var racine = doc.RootElement;
            return new ActiviteCreee(
                racine.GetProperty("id").GetString() ?? "",
                racine.GetProperty("cipher").GetString() ?? "",
                racine.GetProperty("encoded_text").GetString() ?? "");
        }

        public async Task<IReadOnlyList<ActiviteDto>> ListerActivitesAsync(string campagneId, CancellationToken ct = default)
        {
            var chemin = "/rest/v1/activities"
                + $"?campaign_id=eq.{Uri.EscapeDataString(campagneId)}"
                + "&select=id,title,day,slot_start,slot_end,points,cipher,status,encoded_text"
                + "&order=day.asc,slot_start.asc";

            using var requete = RequeteAuthentifiee(HttpMethod.Get, chemin, null);
            using var doc = JsonDocument.Parse(await EnvoyerAsync(requete, ct));

            var liste = new List<ActiviteDto>();
            foreach (var element in doc.RootElement.EnumerateArray())
            {
                liste.Add(new ActiviteDto(
                    element.GetProperty("id").GetString() ?? "",
                    element.GetProperty("title").GetString() ?? "",
                    element.GetProperty("day").GetInt32(),
                    HeureCourte(element.GetProperty("slot_start").GetString()),
                    HeureCourte(element.GetProperty("slot_end").GetString()),
                    element.GetProperty("points").GetInt32(),
                    element.GetProperty("cipher").GetString() ?? "",
                    element.GetProperty("status").GetString() ?? "",
                    element.TryGetProperty("encoded_text", out var texte) ? texte.GetString() ?? "" : ""));
            }
            return liste;
        }

        public Task<ResultatReponse> DemarrerTentativeAsync(string activiteId, CancellationToken ct = default)
            => AppelJeuAsync(new { activity_id = activiteId, action = "start" }, ct);

        public Task<ResultatReponse> SoumettreReponseAsync(string activiteId, string reponse, CancellationToken ct = default)
            => AppelJeuAsync(new { activity_id = activiteId, action = "submit", answer = reponse }, ct);

        public Task<ResultatReponse> ChoisirAsync(string activiteId, string choix, CancellationToken ct = default)
            => AppelJeuAsync(new { activity_id = activiteId, action = "choose", choice = choix }, ct);

        private async Task<ResultatReponse> AppelJeuAsync(object corpsObjet, CancellationToken ct)
        {
            using var requete = RequeteAuthentifiee(HttpMethod.Post, "/functions/v1/play-activity", JsonSerializer.Serialize(corpsObjet));
            using var doc = JsonDocument.Parse(await EnvoyerAsync(requete, ct));
            var racine = doc.RootElement;

            var issue = racine.TryGetProperty("outcome", out var o) ? o.GetString() ?? "" : "";
            var progression = racine.GetProperty("progress");
            return new ResultatReponse(issue, LireProgression(progression));
        }

        private static ProgressionDto LireProgression(JsonElement p)
        {
            DateTimeOffset? delai = null;
            if (p.TryGetProperty("deadline_at", out var d) && d.ValueKind == JsonValueKind.String)
            {
                delai = DateTimeOffset.Parse(d.GetString()!, System.Globalization.CultureInfo.InvariantCulture);
            }
            return new ProgressionDto(
                p.GetProperty("status").GetString() ?? "",
                p.GetProperty("attempts_used").GetInt32(),
                delai,
                p.GetProperty("awarded_points").GetInt32());
        }

        private HttpRequestMessage RequeteAuthentifiee(HttpMethod methode, string chemin, string? corps)
        {
            var session = Session ?? throw new BackendException(HttpStatusCode.Unauthorized, "Connexion requise");
            var requete = new HttpRequestMessage(methode, _baseUrl + chemin);
            requete.Headers.Add("apikey", _cleAnon);
            requete.Headers.Authorization = new System.Net.Http.Headers.AuthenticationHeaderValue("Bearer", session.AccessToken);
            if (corps is not null)
            {
                requete.Content = new StringContent(corps, Encoding.UTF8, "application/json");
            }
            return requete;
        }

        private async Task<string> EnvoyerAsync(HttpRequestMessage requete, CancellationToken ct)
        {
            HttpResponseMessage reponse;
            try
            {
                reponse = await _http.SendAsync(requete, ct);
            }
            catch (Exception exception) when (exception is HttpRequestException or TaskCanceledException)
            {
                throw new BackendException(
                    HttpStatusCode.ServiceUnavailable,
                    "Connexion au serveur impossible : le jeu nécessite une connexion internet.");
            }

            using (reponse)
            {
                var contenu = await reponse.Content.ReadAsStringAsync(ct);
                if (reponse.IsSuccessStatusCode)
                {
                    return contenu;
                }
                throw new BackendException(reponse.StatusCode, MessageErreur(contenu, reponse.StatusCode));
            }
        }

        private static string MessageErreur(string contenu, HttpStatusCode statut)
        {
            try
            {
                using var doc = JsonDocument.Parse(contenu);
                if (doc.RootElement.TryGetProperty("error", out var erreur) && erreur.ValueKind == JsonValueKind.String)
                {
                    return erreur.GetString() ?? "Erreur serveur";
                }
                if (doc.RootElement.TryGetProperty("msg", out var msg) && msg.ValueKind == JsonValueKind.String)
                {
                    return msg.GetString() ?? "Erreur serveur";
                }
            }
            catch (JsonException)
            {
            }
            return $"Erreur serveur ({(int)statut})";
        }

        private static string HeureCourte(string? heure)
        {
            if (string.IsNullOrEmpty(heure)) return "";
            return heure.Length >= 5 ? heure[..5] : heure;
        }

        public Task<BackendSession> ConnecterAsync(string identifiant, string motDePasse, CancellationToken ct = default)
            => SeConnecterAsync(IdentifiantConnexion.EmailDepuisIdentifiant(identifiant), motDePasse, ct);

        public async Task<ProfilDto> ObtenirProfilAsync(CancellationToken ct = default)
        {
            var session = Session ?? throw new BackendException(HttpStatusCode.Unauthorized, "Connexion requise");
            var chemin = "/rest/v1/profiles"
                + $"?id=eq.{Uri.EscapeDataString(session.UserId)}"
                + "&select=id,role,display_name,active";

            using var requete = RequeteAuthentifiee(HttpMethod.Get, chemin, null);
            using var doc = JsonDocument.Parse(await EnvoyerAsync(requete, ct));
            var liste = doc.RootElement;
            if (liste.GetArrayLength() == 0)
            {
                throw new BackendException(HttpStatusCode.Forbidden, "Profil introuvable pour ce compte");
            }

            var profil = liste[0];
            return new ProfilDto(
                profil.GetProperty("id").GetString() ?? "",
                profil.GetProperty("role").GetString() ?? "",
                profil.GetProperty("display_name").GetString() ?? "",
                profil.GetProperty("active").GetBoolean());
        }

        public void Dispose() => _http.Dispose();
    }
}
