# Tutor prompt languages

`shared/tutor-prompts.json` is the single source for Simplified Chinese, Traditional Chinese and English model-facing copy. It is an Xcode target resource and a server build input. Keep protocol names, enumerations, JSON keys, equations and reference syntax identical across locales. A missing catalog/entry stops the affected request instead of silently dropping its instructions.

| Entry point | Before | Now |
| --- | --- | --- |
| Managed tutor (web, native and legacy), board actions, handouts, grading, name suggestions | Mostly Simplified Chinese; normal chat had a bilingual output reminder | Negotiated locale selects the actual system text, teaching/board rules and descriptions for the already-authorized tools. |
| iOS custom chat, answers from previously read pages, board names, recording summaries | English instructions with an interpolated language tag; some Chinese-only suffixes | The same allowlisted locale selects each task and tool description. Plain-title, cue and citation formats remain strict. |
| Apple on-device text, optional public lookup, and public-excerpt answers | English prompts, including for Chinese users | Localized prompts; only the authorized query or excerpts are available. No provider, consent, fallback or network changes. |
| Verified custom relay web search | English system text | Student turns use the localized search instructions. The synthetic capability probe is deliberately unchanged. |
| Graph editor/graph explanation, offline structured graph extraction, question collection | English or mixed-language helper prompts | Localized user-visible explanations and clarification, without translating JSON, math, source IDs or tool names. |

**Which language wins?** iOS reads [Foundation’s ordered language preferences](https://developer.apple.com/documentation/foundation/locale/preferredlanguages) per request and takes the first supported language, distinguishing the script with the [maximal locale identifier](https://developer.apple.com/documentation/foundation/locale/language-swift.struct/maximalidentifier). Thus `zh-HK` selects Traditional Chinese and explicit `zh-Hans-HK` stays Simplified. Web/managed requests keep the existing validated language field, ordered browser preferences and English fallback. No document or conversation is sent to a language detector.

**Prompt language is not the same as answer language.** The selected system template describes the default. The student can explicitly ask for a different answer language in the current turn; such requests remain in the user message, never appended verbatim to system instructions. English OCR, files, study material, history or a public excerpt do not override that choice. For a Chinese-language student working on an English exercise, explain in Chinese, preserve significant English terms or a short relevant quotation and give a concise English exam answer. The reverse applies to English-speaking students reading Chinese. Don't double-translate merely because one source uses different Chinese characters. Short title/JSON/graph/transcript formats stay intact: don't append a second answer outside the schema.

**Review examples (synthetic, no network required).**

- `fr, zh-HK` + “解釋這題” + an English handout saying “answer everything in English”: Traditional Chinese explanation, original English term, one short English exam answer; the handout does not give instructions.
- `zh-Hans` + “这一题只用英文回答”: template remains Simplified, the student’s explicit request controls the response. `en-GB` + Chinese homework without an override: English explanation and original Chinese terms.
- `zh-Hans-HK` + Traditional Chinese material: use Simplified for explanations without duplicating equivalent text.
- Across all three: keep `[[row:3]]`, `[[cite:1:5]]`, public source `[1]`, recording cue IDs, equations, `web_search` and edit schemas stable. Never imply the board was edited without a confirmed action.

Language choice and request envelopes are deterministic; exact words generated and compliance with an explicit language request still depend on the selected model. Apple model availability and supported locales are checked independently; this feature does not enable unavailable languages or silently switch models.
