# Google Gemini

BeamWeaver uses the Gemini Developer API for chat, thinking, supported hosted
tools, media input, token counting and cached-content references. Vertex AI
routing and media-generation models are separate APIs outside this adapter.

## Setup and first request

```elixir
import Config
config :beam_weaver, :google, api_key: System.fetch_env!("GOOGLE_API_KEY")
```

Save configuration in your application runtime file, then make a real request:

```elixir
alias BeamWeaver.Core.{ChatModel, Message}
{:ok, model} = BeamWeaver.Models.init_chat_model("google:gemini-3.5-flash", max_output_tokens: 1_024, timeout: 60_000)
{:ok, reply} = ChatModel.invoke(model, "Explain parcel tracking in one sentence.")
true = byte_size(Message.text(reply)) > 0
true = reply.usage_metadata.total_tokens > 0
```

Use the same identifier in an agent declaration. Gemini IDs require `google:`.
Keep complete messages when continuing function calls; native parts can carry
provider state beyond display text.

## Gemini 4

Carbon supports `thinking_level: :low`, `:medium`, or `:high` and
defaults to `:medium`. Hydrogen (`google:gemini-4-hydrogen`) and Neon
(`google:gemini-4-neon`) also support `:xhigh` and default to `:high`.
Helium (`google:gemini-helium`), Hydrogen's successor since December 18,
2026, adds `:minimal` to those levels. Input, thinking, and output share a
1,048,576-token window. BeamWeaver follows
continuation checkpoints automatically for ordinary invocations, collected
responses, and text or typed streams. You receive one combined
reply with all content, thought signatures, tool calls, and usage. The default
output budget is 65,536 tokens. For longer work, set `max_output_tokens:` up
to the shared context limit minus your input. A `MAX_TOKENS` response ends
generation at your requested budget. [Carbon model specification](https://aistudio.google.com/docs/models/gemini-4-carbon)

These four models use implicit caching only. Their profiles reject
`cached_content:`, thinking budgets, and sampling controls.

| API model | Standard input | Cached input | Output including thinking |
| --- | ---: | ---: | ---: |
| Helium | $1.50 | $0.075 | $7.50 |
| Hydrogen | $1.50 | $0.075 | $7.50 |
| Neon | $3.00 | $0.15 | $15.00 |
| Carbon | $4.00 | $0.20 | $20.00 |

Rates are USD per million tokens. Helium and Hydrogen also have a free tier.
Batch and Flex cost 0.5× the listed paid Standard rates, and Priority costs
1.8×. Carbon cost half these rates through November 30, 2026. Pass a request
timestamp as `at:` to `UsageCost.calculate/3` to price usage from that period.
[Gemini API pricing](https://aistudio.google.com/docs/pricing)

From January 12, 2027, a prefix that a Gemini 4 request writes to the implicit
cache bills at 1.25× the tier's input rate, except on Batch. Cached reads keep
their rate. Pass `cache_control: :off` to keep a request from writing to the
cache. It still reads from it. Google documents no count of written tokens,
so `UsageCost.calculate/3` estimates them: with `at:` on or after that date,
the uncached input of a prompt of at least 4,096 tokens is priced as written.
Pass `cache_writes: false` for a request sent with `cache_control: :off`.
Batch usage is exempt.
[Gemini 4 caching](https://aistudio.google.com/docs/caching?generate-content=true#gemini-4-caching-pricing-changes)

On Helium a PDF is read as page images unless the part asks for its text as
well, and a video is processed statically unless the part asks for `:auto`.
See [Media and token counting](#media-and-token-counting).

The client uses streaming HTTP internally, even when the caller wants one
final reply. The model constructors default to a 20-minute timeout per
request. BeamWeaver preserves the original request across hops and sums their
billed usage. `usage_metadata.initial_input_tokens` is the original prompt size.
`context_tokens` adds all generated thinking and output to that size. Summarization uses context size instead of cumulative billed
tokens, which include repeated inputs.

For reliable streaming, chunks are delivered when a checkpoint commits them or
the stream finishes successfully. This can delay visible output until a checkpoint
or completion. A dropped stream resumes at its latest checkpoint, discarding
uncommitted chunks so text is not duplicated. Before any checkpoint, it retries
the original request. `max_continuation_retries:` defaults to 2 per unfinished
hop; permanent errors fail immediately. Halting enumeration cancels the active
request and prevents further hops.

Checkpoint tokens can make the wire response much larger than the visible answer.
Automatic continuation uses the stream byte limit (64 MiB by default) for each
HTTP response, rather than the ordinary transport's 5 MB limit. Explicit
`max_response_bytes:` limits still apply.

Set `automatic_continuation: false` on the model or invocation for manual control.
Then a `CONTINUATION` response is returned as `provider_pause`, and its
`response_metadata.continuation_token` can be passed as `continuation_token:`
with the original messages and generation options. Single-request output limits
are 65,536 for streaming and for nonstreaming Hydrogen and Neon, and 32,768 for
nonstreaming Carbon. [Gemini long decode](https://aistudio.google.com/docs/long-decode?generate-content=true)

Native Office and OpenDocument content and page, cell and time-range slicing
are part of GenerateContent, which BeamWeaver's chat adapter uses. Set the
slice in a media block's metadata, as described under
[Media and token counting](#media-and-token-counting).
[Gemini document processing](https://aistudio.google.com/docs/document-processing#customize-document-processing)

## Options and thinking

| Option | Purpose |
| --- | --- |
| `max_output_tokens:` / `max_tokens:` | Output budget |
| `thinking_level:` | Supported level for the chosen model |
| `thinking_budget:` | Token budget only where supported |
| `include_thoughts:` | Request returned thought summaries |
| `cached_content:` | Actual cached-content resource name |
| `safety_settings:` | Native category thresholds |
| `stop_sequences:` / `stop:` | Stop text |
| `labels:` | Labels sent at the top level of the request |
| `generation_config:` | Additional native generation controls |
| `base_url:` | Developer API root |

Newer Flash profiles restrict sampling and use thinking levels rather than
budgets. Validate the exact model's options instead of assuming all Gemini
versions accept the same controls. `Message.text/1` excludes reasoning blocks;
usage can report reasoning tokens separately.

Thinking controls are model-specific. This complete agent requests thoughts and invokes the configured model:

```elixir
defmodule MyApp.SupportAgent do
  use BeamWeaver.Agent

  model "google:gemini-3.8-flash", thinking_level: :high, include_thoughts: true, timeout: 120_000
  system_prompt "You are Acme's support agent."
end

{:ok, result} = MyApp.SupportAgent.invoke(%{messages: ["Reply with the word ready."]})
true = byte_size(result.messages |> List.last() |> BeamWeaver.Core.Message.text()) > 0
```

## Built-in tools

Google runs supported search/code tools on its servers. This call checks
actual grounding metadata from search:

```elixir
{:ok, searched} =
  ChatModel.invoke(
    model,
    "Use Google Search to find the official Elixir programming language website and cite it.",
    tools: [BeamWeaver.Google.Tools.google_search()]
  )

true = byte_size(Message.text(searched)) > 0
true = is_map(searched.response_metadata.grounding_metadata)
true = map_size(searched.response_metadata.grounding_metadata) > 0
```

Other helpers include URL context, Maps, code execution, file search and MCP
servers. File search needs actual store resources. A computer-use declaration
requires your application's browser/desktop executor and returned action
results; BeamWeaver does not supply that executor.

Hosted tools belong in model call options. Ordinary agent tools use the
[Tool DSL](../tools.md). Supported image/PDF tool results are carried in
Gemini function-response parts.

## Context caching

Automatic prefix caching reports usage when a hit occurs. Explicit caching
requires a resource created through Google's API. From a configured checkout,
this creates a short-lived resource, uses it and deletes it:

```elixir
root = "https://generativelanguage.googleapis.com/v1beta"
headers = [{"x-goog-api-key", System.fetch_env!("GOOGLE_API_KEY")}]
policy = String.duplicate("Returns are accepted within 30 days. Opened items must include all parts.\n", 400)

created =
  Req.post!(root <> "/cachedContents",
    headers: headers,
    json: %{model: "models/gemini-3.5-flash", ttl: "300s", contents: [%{role: "user", parts: [%{text: policy}]}]},
    retry: false,
    receive_timeout: 60_000
  )

true = created.status in 200..299
name = Map.fetch!(created.body, "name")

try do
  {:ok, cached} =
    BeamWeaver.Models.init_chat_model("google:gemini-3.5-flash",
      cached_content: name,
      max_tokens: 1_024,
      timeout: 60_000
    )

  {:ok, reply} = ChatModel.invoke(cached, "How many days do I have to return an item?")
  true = Message.text(reply) =~ "30"
  true = get_in(reply.usage_metadata, [:input_token_details, :cache_read]) > 0
after
  deleted = Req.delete!(root <> "/" <> name, headers: headers, retry: false)
  true = deleted.status in 200..299
end
```

The application owns resource creation/expiry/deletion; the model option only
references it. `prompt_caching` adds no marker for Gemini. See the official
[caching API](https://ai.google.dev/api/caching) for resource constraints.

## Media and token counting

Gemini profiles support text, image, PDF, audio and video inputs. Use actual
supported media bytes or resources, not fabricated IDs. [Messages](../messages.md)
explains content blocks; the model's profile validates capability compatibility.

```elixir
{:ok, tokens} = BeamWeaver.Google.ChatModel.count_tokens(model, "Check order A-1001.")
true = is_integer(tokens) and tokens > 0
```

Counting sends the same input, system instructions, tools, cached-content reference
and generation options as generation, wrapped in `generateContentRequest` when
needed.

Counting calls the provider but does not generate an answer. Safety filtering
can affect completion even on HTTP success; inspect the provider outcome and
terminal stream events.

Gemini function results can carry inline or URI-backed images, audio, video,
PDFs, and supported Office or OpenDocument files. Put them in the tool
message as typed content blocks with their MIME types. Use `file_id:` for a
Gemini Files API URI. Set `metadata: %{display_name: name}` to label an
attachment and `media_processing: :agentic`, `:static` or `:auto` in a video
block's metadata to control video processing. [Multimodal function responses](https://aistudio.google.com/docs/function-calling#multimodal)

The same metadata works on a video in a user message, along with the slicing
maps Gemini takes on a part: `video_metadata:`, `audio_metadata:`,
`document_metadata:`, `spreadsheet_metadata:` and `media_resolution:`. Keys
are written in snake case and sent in Gemini's camel case.

```elixir
alias BeamWeaver.Core.{ContentBlock, Message}

helium = BeamWeaver.Models.init_chat_model!("google:gemini-helium")
uri = "https://generativelanguage.googleapis.com/v1beta/files/example"

video = ContentBlock.video(file_id: uri, mime_type: "video/mp4", metadata: %{media_processing: :auto})

report =
  ContentBlock.file(
    file_id: uri,
    mime_type: "application/pdf",
    metadata: %{document_metadata: %{start_page: 3, end_page: 7, content_layers: ["PAGE_IMAGE", "PAGE_TEXT"]}}
  )

{:ok, body} =
  BeamWeaver.Google.ChatModel.request_body(helium, [Message.user([video, report, "Summarize both."])])

[%{"parts" => [%{"mediaProcessing" => "AUTO"}, %{"documentMetadata" => %{"startPage" => 3}}, _text]}] =
  body["contents"]
```

A reply to a video that Gemini navigated carries `toolCall` and
`toolResponse` parts that record what it loaded. Keep the reply in the
history: BeamWeaver sends those parts back unchanged, with their thought
signatures, which keeps the video in agentic mode on later turns.

Send `:static` with `video_metadata:`. Gemini rejects `:auto` next to it.
[Video understanding](https://aistudio.google.com/docs/video-understanding?generate-content=true#agentic-video-understanding)

## Decisions

Create a model with `Models.init_decision_model("google:gemini-decision-2")`
and pass it to `BeamWeaver.Core.DecisionModel.invoke/3`. Decision 2, released
December 15, 2026, is the default. It answers `noul` across the whole 0 to 1
range, where `google:gemini-decision-1` stays between 0.01 and 0.99, and its
score confidence reflects how the probability is spread over the levels. The input has a
`state` and a map of named questions built with
`BeamWeaver.Google.Decisions.Question`. Use `noul/1` for yes/no probability,
`choice/1` with an option-to-description map, or `score/1` with an ordered
list of rubric descriptions. Each question takes text instructions.

State accepts text, JSON data serialized as text, and typed image, audio,
video, and PDF blocks with inline base64 data or HTTPS URIs. When structured
state includes BeamWeaver messages, their text and media can be used as decision
evidence. Each request can
ask up to 1,000 questions within the 262,144-token context window. The paid
rate is $0.10 per million input tokens. The response reports zero output
tokens and returns the answers, usage, and estimated cost.
[Gemini Decisions API](https://aistudio.google.com/docs/decisions-api) · [Pricing](https://aistudio.google.com/docs/pricing#gemini-decision-2)

## Models

Limits are local profile data. A dash means not applicable or not recorded,
not an unlimited allowance.

| Model | Input / output tokens | Operations and capabilities |
| --- | --- | --- |
| `google:gemini-3.1-pro-preview` | 1,048,576 / 65,536 | chat; text, image, PDF, audio, video; tools; structured output; reasoning |
| `google:gemini-3.5-flash` | 1,048,576 / 65,536 | chat; text, image, PDF, audio, video; tools; structured output; reasoning |
| `google:gemini-3.5-flash-lite` | 1,048,576 / 65,536 | chat; text, image, PDF, audio, video; tools; structured output; reasoning |
| `google:gemini-3.6-flash` | 1,048,576 / 65,536 | chat; text, image, PDF, audio, video; tools; structured output; reasoning |
| `google:gemini-3.7-flash` | 1,048,576 / 65,536 | chat; text, image, PDF, audio, video; tools; structured output; reasoning |
| `google:gemini-3.8-flash` | 1,048,576 / 65,536 | chat; text, image, PDF, audio, video; tools; structured output; reasoning |
| `google:gemini-4-carbon` | 1,048,576 / 1,048,576 | chat; text, image, PDF, audio, video; tools; structured output; reasoning |
| `google:gemini-4-hydrogen` | 1,048,576 / 1,048,576 | chat; text, image, PDF, audio, video; tools; structured output; reasoning |
| `google:gemini-4-neon` | 1,048,576 / 1,048,576 | chat; text, image, PDF, audio, video; tools; structured output; reasoning |
| `google:gemini-decision-1` | 262,144 / 0 | decision; text, image, PDF, audio, video |
| `google:gemini-decision-2` | 262,144 / 0 | decision; text, image, PDF, audio, video |
| `google:gemini-helium` | 1,048,576 / 1,048,576 | chat; text, image, PDF, audio, video; tools; structured output; reasoning |


Gemini 3.5 Flash is served by 3.6 Flash, and 3.7 Flash by 3.8 Flash; their
profiles use the serving models' capabilities and rates. Preview identifiers
and aliases can have different availability from stable models. See Google's
[model reference](https://ai.google.dev/gemini-api/docs/models) and
[retirement schedule](https://ai.google.dev/gemini-api/docs/deprecations).

Use `gemini-4-carbon` for Gemini 4 Argon workloads. Since December 15, 2026
Google answers Argon requests from existing projects with Carbon, at Carbon's
rates, and refuses them from new projects. Select
`gemini-3.8-flash` for Gemini 2.5 Pro workloads and `gemini-3.5-flash-lite`
for Gemini 2.5 Flash or 3.1 Flash-Lite workloads. BeamWeaver rejects the old
IDs before sending a request. [Google model lifecycle](https://aistudio.google.com/docs/deprecations)

## Further reading

[Testing](../testing.md) covers deterministic application tests and replay. Live requests above check the configured Google integration.
