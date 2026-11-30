// Edge Function entry point. Logic and tests: logic.ts, gemini.ts, *.test.ts.
import { handle } from "./logic.ts";
import { createQuota } from "../_shared/quota.ts";

Deno.serve((req) =>
  handle(
    req,
    {
      placesKey: Deno.env.get("GOOGLE_MAPS_API_KEY"),
      publishableKeys: Deno.env.get("SUPABASE_PUBLISHABLE_KEYS"),
      geminiKey: Deno.env.get("GOOGLE_GEMINI_API_KEY"),
      geminiModel: Deno.env.get("GEMINI_MODEL"),
      quota: createQuota(
        {
          supabaseUrl: Deno.env.get("SUPABASE_URL"),
          secretKeys: Deno.env.get("SUPABASE_SECRET_KEYS"),
          salt: Deno.env.get("RATE_LIMIT_SALT"),
        },
        fetch,
      ),
    },
    fetch,
  )
);
