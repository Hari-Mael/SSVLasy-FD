using System.Globalization;
using System.Text;
using System.Text.RegularExpressions;

namespace Sahavola.Backend
{
    public static class IdentifiantConnexion
    {
        private const string DomaineMembres = "members.sahavola.app";

        public static string LoginDepuisPseudonyme(string pseudonyme)
        {
            var decompose = pseudonyme.Normalize(NormalizationForm.FormD);
            var sb = new StringBuilder();
            foreach (var c in decompose)
            {
                if (CharUnicodeInfo.GetUnicodeCategory(c) != UnicodeCategory.NonSpacingMark)
                {
                    sb.Append(c);
                }
            }
            var minuscules = sb.ToString().Trim().ToLowerInvariant();
            var avecTirets = Regex.Replace(minuscules, @"[\s_]+", "-");
            var seulsValides = Regex.Replace(avecTirets, @"[^a-z0-9-]", "");
            var uniques = Regex.Replace(seulsValides, "-+", "-");
            return uniques.Trim('-');
        }

        public static string EmailDepuisIdentifiant(string identifiant)
        {
            var nettoye = identifiant.Trim();
            if (nettoye.Contains('@'))
            {
                return nettoye;
            }
            return $"{LoginDepuisPseudonyme(nettoye)}@{DomaineMembres}";
        }
    }
}
