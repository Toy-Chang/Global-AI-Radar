# Global AI Radar

A native macOS app that collects primary-source AI news, filters and ranks it locally, and uses an LLM you configure for classification, summaries, daily/weekly briefings and paragraph-aligned English–Chinese reading. Everything runs and is stored on your Mac; there is no server.

## Download

**[⬇ Download Global AI Radar v1.0.0 for Mac · 下载 DMG](https://github.com/Toy-Chang/Global-AI-Radar/releases/download/v1.0.0/Global-AI-Radar-v1.0.0-arm64.dmg)**

macOS 14+ · Apple Silicon (arm64) · 2.32 MB

The app is ad-hoc signed and has not been notarized by Apple.

[Installation guide](#install) · [Release notes](https://github.com/Toy-Chang/Global-AI-Radar/releases/tag/v1.0.0) · [中文简介](#中文简介)

## Technical details

- **Stack:** Swift 6.4 (Swift 5 language mode), SwiftUI, Swift Concurrency, URLSession, system SQLite3, Keychain (Security), UserNotifications, ServiceManagement
- **Dependencies:** none (no third-party packages)
- **Build:** Swift Package Manager with Xcode Command Line Tools; full Xcode is not required

## Features

| Area | What it does |
|---|---|
| Briefings | Daily briefing and weekly review on a schedule, with history. The LLM may only pick and comment on collected items; unknown ids are dropped. Without a key, or on LLM failure, a locally ranked briefing is produced |
| Feed | Categories: AI Engineering, Models & Products, Open Source, Research, Industry. Search over titles, Chinese titles, summaries, tags, sources and body text |
| Bilingual reader | English left, Chinese right, aligned per paragraph. Synced or independent scrolling, bilingual / English / Chinese modes, focus mode, adjustable font size |
| AI analysis | Summary, key points, insights and concept notes in a separate panel labelled "not a translation" |
| Sources | Add, edit, delete, enable, disable, group, fetch one source now; last status, item count and error per source |
| Models | Toolbar menu to switch provider and model in one click; full provider editor in Settings |
| Menu bar | Status, last/next run, refresh now, generate briefing, pause/resume, quit |

Each article shows where its text came from: full text from the publisher's feed, feed excerpt, abstract, reader-mode extraction of the public page, or metadata only. The app never writes article text itself. Pages that need login or JavaScript cannot be extracted; the app says so and links to the original.

## Install

1. [Download the DMG](https://github.com/Toy-Chang/Global-AI-Radar/releases/download/v1.0.0/Global-AI-Radar-v1.0.0-arm64.dmg), open it, and drag **Global AI Radar** to Applications.
2. The app is ad-hoc signed, not notarized. On first launch, right-click the app → Open, or allow it in System Settings → Privacy & Security.
3. Settings → Models: enter an API key for a provider, then **Test connection**.

Without a key you still get collection, de-duplication, local scoring, English reading and local briefings.

## API providers

| Provider | Protocol | Base URL | Default model |
|---|---|---|---|
| DeepSeek (default) | OpenAI compatible | `https://api.deepseek.com` | `deepseek-flash` |
| UUAPI (OpenAI) | OpenAI compatible | `https://uuapi.io/v1` | set by user |
| UUAPI (Anthropic) | Anthropic compatible | `https://uuapi.io` | set by user |
| Custom | either | any HTTPS URL | any |

- Configurable: name, protocol, base URL, model ID, temperature (can be omitted), max tokens, timeout, extra request JSON, JSON-output switch, input/output price.
- DeepSeek sends `{"thinking":{"type":"disabled"}}` by default to save output tokens. Default prices are for cost estimates only and can be edited.
- If an endpoint answers HTTP 400, the request is retried once without optional parameters (temperature, extra JSON, `response_format`).
- No automatic failover between providers.
- API keys are stored only in the login Keychain (generic password, this-device-only). They are not in the settings database, logs, the repository or the DMG.
- The LLM receives only article text needed for the task. It has no tools, no web access and no access to local files.

## How it works

```
Source adapters (isolated per source, one retry on network errors)
  → URL normalization dedup → content-hash dedup
  → cross-source clustering (title token Jaccard ≥ 0.6, different sources only)
  → local pre-scoring and filtering
  → LLM classify / score / summarize (batched, cached by content hash)
  → on-demand translation (user-triggered, resumable, paragraph-aligned)
  → briefings and notifications
```

Scoring guidance in the prompt: AI engineering 40%, models & products 25%, open source 20%, research 10%, industry 5%. This steers ranking; it is not a quota. Scores (0–100) are shown as badges: dashed border = local pre-score, solid = AI score.

**Prompt-injection mitigation.** Web text is wrapped as data in `<untrusted>` tags (forged tags are neutralized), the system prompt forbids following it, output must be JSON and is validated (score clamped, unknown categories and ids discarded), and texts matching common injection phrases are flagged in the reader. This lowers the risk; it cannot catch every phrasing.

**Budget.** Daily token, daily cost and per-task limits are off by default (0 = no limit) and can be set in Settings. When set, each call is checked against an estimate before it is sent. Usage and estimated cost are recorded locally in either case. Long translations save progress per chunk and resume where they stopped.

**Schedule.** Daily briefing 08:30, weekly review Sunday 20:00, background refresh every 3 hours (all configurable). An in-app timer checks once a minute and does not keep the Mac awake. After wake or launch, only the latest missed slot runs. A period that succeeded is not run again, a running job blocks a duplicate, and failures retry with a delay (default 3 attempts). Runs cut off by quit or crash are marked interrupted on next launch. Closing the window keeps the app in the menu bar; launch at login uses `SMAppService`.

## Sources

39 built-in sources are written to the database on first launch and can be edited freely afterwards. A live check with `radar-cli sources` on 2026-12-19 fetched 38 of 39; the failing one is Reddit, which is disabled by default.

| Group | Sources | Method |
|---|---|---|
| Official | OpenAI News, Google DeepMind, Google AI Blog, Google Research, Microsoft Research, NVIDIA Developer, AWS Machine Learning | RSS / Atom |
| Official | Anthropic News, Anthropic Engineering | official `sitemap.xml` + page metadata |
| Official | Google Developers Blog (AI filter) | RSS; items carry no publish date |
| Official | Meta AI Blog | links from the blog index page; depends on page structure |
| Releases | Claude Code, Codex CLI, Gemini CLI, MCP spec, Claude Agent SDK, OpenAI Agents SDK, LangGraph, Browser Use, Ollama, vLLM; GitHub Changelog (AI filter) | GitHub Releases Atom / RSS |
| Community | Hacker News (≥80 points, AI keywords) | Algolia API |
| Community | GitHub rising AI repos (stand-in for Trending) | GitHub Search API |
| Community | Hugging Face Blog, Hugging Face trending models | RSS / public API |
| Newsletters | Latent Space, Simon Willison, The Rundown AI, Ben's Bites, Interconnects, Import AI, LangChain Blog | RSS |
| Newsletters | The Batch | official `sitemap.xml` |
| Evaluation | Arena (LMArena) blog | official `sitemap.xml` |
| Evaluation | OpenRouter new models (stand-in for Rankings) | public Models API |
| Research | Hugging Face Daily Papers; arXiv cs.AI + cs.CL + cs.SE with agent/RAG/code keywords | public API; official RSS |

Not included: **Reddit** (unauthenticated RSS/JSON returns 403/404; needs an OAuth app), **X** (paid API), **Artificial Analysis** (legacy API returns 410; new API needs a key), **OpenRouter Rankings page** (no public API), **arXiv query API** (frequent HTTP 429; RSS is used instead).

## Build from source

```zsh
git clone <repo-url> && cd <repo-dir>
swift test --disable-sandbox           # unit tests
./scripts/build-app.sh                 # → dist/Global-AI-Radar-v1.0.0-arm64.dmg
KEEP_APP=1 ./scripts/build-app.sh      # also keep dist/Global AI Radar.app
swift run --disable-sandbox radar-cli sources /tmp/radar-check.sqlite   # live per-source check
```

Requires Xcode Command Line Tools (`xcode-select --install`). `--disable-sandbox` is only needed when SwiftPM runs inside another sandbox; it is harmless in a normal terminal. Forks should set `BUNDLE_ID=...` when building.

The macOS 27 SDK declares `@State` as a macro whose compiler plugin ships only with full Xcode. The sources use `typealias ViewState = SwiftUI.State`, the same property wrapper, so the app builds with Command Line Tools alone.

`GAR_DATA_DIR=<dir>` makes the app use another data directory (testing, separate profiles).

```
Sources/RadarCore/       core library, no UI
  Sources/               source adapters, RSS/Atom parser, built-in source list
  Text/                  HTML to paragraphs, URL normalization, date parsing
  Processing/            local scoring, dedup and clustering
  LLM/                   provider client, Keychain, budget gateway, injection guard, analyze / translate / briefing tasks
  Scheduling/            schedule slots, catch-up and retry decisions (pure functions)
  Storage/               SQLite wrapper and tables
  Engine/                collection pipeline and job orchestration
Sources/GlobalAIRadar/   SwiftUI app
Sources/RadarCLI/        command-line live source check
Tests/RadarCoreTests/    unit tests
scripts/                 packaging script and icon generator
```

Data: `~/Library/Application Support/GlobalAIRadar/radar.sqlite`. Keychain service: `io.github.globalairadar.provider-key`.

## Tests

`swift test`: 32 tests, all passing on macOS 27.3 / Apple Silicon. LLM calls are tested against a mock HTTP client. Covered: feed, sitemap and API parsing; per-source failure isolation and network retry; URL, hash and cross-source dedup; prefilter; OpenAI and Anthropic request shapes; error mapping and retries; the HTTP 400 fallback; provider switching without failover; budget limits; injection markers and output validation; analysis cache; paragraph alignment, trivial-paragraph copy and resumable translation; briefing id validation; schedule catch-up, de-duplication, retry and give-up; interrupted-run recovery; real Keychain round trip; persistence across reopen.

Manually checked: the built app launched from the DMG, caught up the missed daily and weekly jobs, and quit cleanly. Real DeepSeek and UUAPI calls were made from the app by the author.

## Known limitations

- Ad-hoc signature, not notarized. A rebuilt app has a new signature, so Keychain may ask again for access to stored keys.
- Notifications, login item and menu-bar interactions have no automated tests.
- Reader-mode extraction is rule-based and runs no JavaScript; code block indentation is not preserved.
- Cross-source clustering compares titles only; differently worded reports of one event may stay separate.
- Without an LLM, ranking relies on keyword rules.
- arm64 only.

## License

[MIT License](LICENSE) © 2026 Hanxin Zhang

---

## 中文简介

Global AI Radar 是本地运行的 macOS 全球 AI 情报与双语技术阅读应用。它采集国际一手 AI 资讯，在本地做去重和预评分，再用你配置的 LLM 分类、摘要、生成每日和每周简报，并提供英文原文与中文译文按段落对应的双栏阅读。数据全部保存在本机，API Key 只存在 macOS 钥匙串中。

- 安装：[下载 DMG](https://github.com/Toy-Chang/Global-AI-Radar/releases/download/v1.0.0/Global-AI-Radar-v1.0.0-arm64.dmg) 并打开，把应用拖到「应用程序」。应用未公证，首次打开请右键 → 打开。
- 配置：设置 → 模型服务，填写 DeepSeek 或 UUAPI 的 Key 并测试连接；主窗口工具栏可以一键切换模型。
- 不填 Key 也能采集资讯、阅读英文原文、查看本地排序简报。
- 构建：安装 Xcode Command Line Tools 后运行 `./scripts/build-app.sh`。
