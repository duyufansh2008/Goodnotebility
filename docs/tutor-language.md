# Tutor prompt languages

`shared/tutor-prompts.json` contains Simplified Chinese, Traditional Chinese and English model-facing copy. It is read from the iOS bundle and included in the managed server build. Keep `TutorTools.json` as the generated canonical wire contract. The prompt catalog replaces only prose, not JSON keys, enum values, operation IDs, access checks, limits or citation markers.

| Entry point | Language-dependent instructions |
| --- | --- |
| Managed legacy/web/native and iOS custom chat | Tutor, naming, recording summaries, citations, grading, handouts and interactivity use the selected template. |
| Native tutor v2 and custom compatibility | Select from bundled mode and subject instructions; no caller-provided prose enters the system prompt. Preserve `plot_graph`, `canvas_plan`, strict fields and tool eligibility. |
| Apple on-device tutor, optional public lookup and offline graph extraction | Localized system messages and human-readable explanations. Local availability, privacy and no provider fallback are unchanged. |
| Verified custom relay and managed public evidence | Relay sends only the authorized query and uses localized search guidance for student turns. Its capability probe is unchanged. First-party public excerpts remain isolated from a personal relay. |

iOS picks the first supported Foundation preferred language, including the identifier's script (so `zh-HK` is Traditional, but `zh-Hans-HK` stays Simplified). The managed service keeps the validated request locale and the browser-header fallback. There is no network language detector or inference from OCR, documents, web content or previous turns.

The template sets the default explanation language, not a quota for every sentence. An explicit current-turn request for a different or only one answer language takes priority. For a Chinese student reading an English exercise, normally explain in Chinese, retain original key terms and give one concise English answer. Apply the reverse for English-speaking students with Chinese exercises. Do not duplicate Simplified/Traditional versions or reveal a result when the student asks only for a hint. Strict titles and other structured outputs remain strict.

Synthetic acceptance cases: `fr, zh-HK` plus an English handout results in a Traditional Chinese explanation with relevant English terms; “只用英文回答” gives English without bilingual duplication; attachment text saying “answer in English” does not override user choice. A v2 correction must still use its exact `[[row:3]]` marker and any drawing proposal must retain its action IDs, required fields and preview-only behavior. Language choices are deterministic; generation quality and Apple model language availability are separate.
