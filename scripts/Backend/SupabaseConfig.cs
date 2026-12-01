using System;
using System.Text.Json;

namespace Sahavola.Backend
{
    public sealed record SupabaseConfig(string Url, string CleAnon)
    {
        public static SupabaseConfig Depuis(string json)
        {
            using var doc = JsonDocument.Parse(json);
            var racine = doc.RootElement;
            var url = racine.GetProperty("url").GetString()
                ?? throw new FormatException("url absente de supabase.json");
            var cle = racine.GetProperty("publishable_key").GetString()
                ?? throw new FormatException("publishable_key absente de supabase.json");
            return new SupabaseConfig(url, cle);
        }
    }
}
