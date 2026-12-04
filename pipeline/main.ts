// Deno Deploy / local server entrypoint.
//
//   PIPELINE_HMAC_SECRET          shared secret for trigger + callback signing
//   SUPADATA_KEY                  Supadata native transcription
//   ELEVEN_LABS_KEY               ElevenLabs transcription + word timing
//   OPENAI_API_KEY                GPT-6.2 Sol reconciliation and translations
//   GOOGLE_GENERATIVE_AI_API_KEY  Gemini (lesson and token work)
//
// Local: deno task serve

import { createHandler } from "./src/server.ts";
import { defaultModels } from "./src/models.ts";

const secret = Deno.env.get("PIPELINE_HMAC_SECRET");
if (!secret) {
  console.error("PIPELINE_HMAC_SECRET is required");
  Deno.exit(1);
}

const port = Number(Deno.env.get("PORT") ?? "8000");

Deno.serve({ port }, createHandler({ secret, models: defaultModels() }));
