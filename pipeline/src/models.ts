// Pipeline steps consume the LanguageModel interface so tests can inject mock models.

import { createGoogleGenerativeAI } from "@ai-sdk/google";
import { createOpenAI } from "@ai-sdk/openai";
import type { LanguageModel } from "ai";
import { llmLoggingEnabled, withLlmLogging } from "./llmLogging.ts";

export interface ModelRegistry {
  detectLanguage: LanguageModel;
  detectLanguageFallback?: LanguageModel;
  extractLyrics: LanguageModel;
  reconcileTranscripts: LanguageModel;
  forceAlignmentFallback: LanguageModel;
  addLessons: LanguageModel;
  extractCompounds: LanguageModel;
  rateLessons: LanguageModel;
  translate: LanguageModel;
  // Per-target-language translate models, keyed by iso name. A target language
  // without an entry here uses `translate`.
  translateOverrides?: Record<string, LanguageModel>;
  tokenTranslations: LanguageModel;
}

export interface ModelEnv {
  GOOGLE_GENERATIVE_AI_API_KEY?: string;
  OPENAI_API_KEY?: string;
  PIPELINE_LOG_LLM?: string;
}

export function defaultModels(env: ModelEnv = Deno.env.toObject()): ModelRegistry {
  const google = createGoogleGenerativeAI({ apiKey: env.GOOGLE_GENERATIVE_AI_API_KEY });
  const openai = createOpenAI({ apiKey: env.OPENAI_API_KEY });
  const sol = openai.responses("gpt-6.2-sol");

  // Full model outputs go to the console (PIPELINE_LOG_LLM=0 to silence).
  const log = llmLoggingEnabled(env)
    ? withLlmLogging
    : (model: LanguageModel, _label: string) => model;

  return {
    detectLanguage: google("gemini-2.5-flash"),
    detectLanguageFallback: google("gemini-3.7-flash"),
    extractLyrics: llmLoggingEnabled(env)
      ? withLlmLogging(google("gemini-3.7-flash"), "extract_lyrics", { logPrompt: true })
      : google("gemini-3.7-flash"),
    reconcileTranscripts: log(sol, "reconcile_transcripts"),
    forceAlignmentFallback: llmLoggingEnabled(env)
      ? withLlmLogging(google("gemini-2.5-flash"), "force_alignment_fallback", {
        logPrompt: true,
      })
      : google("gemini-2.5-flash"),
    addLessons: log(google("gemini-3.8-flash"), "add_lessons"),
    extractCompounds: log(google("gemini-3.5-flash-lite"), "extract_compounds"),
    rateLessons: log(google("gemini-3.5-flash-lite"), "rate_lessons"),
    translate: log(sol, "translate"),
    tokenTranslations: log(sol, "add_token_translations"),
  };
}
