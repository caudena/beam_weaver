# OpenAI

BeamWeaver uses Responses by default and also supports Chat Completions,
embeddings, typed decisions, image generation and moderation. A shared provider
name does not mean those endpoints accept the same fields or tool types.

## Setup and first request

Save this in your application's `config/runtime.exs`:

```elixir
import Config
config :beam_weaver, :openai, api_key: System.fetch_env!("OPENAI_API_KEY")
```

```elixir
alias BeamWeaver.Core.{ChatModel, Message}
{:ok, model} = BeamWeaver.Models.init_chat_model("openai:gpt-5.4-mini", max_tokens: 256, timeout: 60_000)
{:ok, reply} = ChatModel.invoke(model, "Explain parcel tracking in one sentence.")
true = byte_size(Message.text(reply)) > 0
true = reply.usage_metadata.total_tokens > 0
```

The same identifier works in an agent's model declaration. `organization:`
and `project:` select account billing context; `base_url:` changes the API
root. Keep trace labels separate from native request metadata.

## Responses or Chat Completions

Responses carries native output items, hosted tools and continuation IDs.
Use Chat Completions when your target endpoint requires that contract:

```elixir
{:ok, chat} =
  BeamWeaver.Models.init_chat_model("openai:gpt-5.4-mini", api: :chat_completions, max_tokens: 256, timeout: 60_000)

{:ok, reply} = ChatModel.invoke(chat, "Write a brief greeting.")
true = byte_size(Message.text(reply)) > 0
```

GPT-6.3 Astra, GPT-6.2 Astra, GPT-6.2 Sol, GPT-6 Astra, GPT-6.1 Sol and
GPT-6.1 Terra require Responses for tool calls. GPT-6-Cyber, GPT-5.6 Cyber and
the Healthcare and Law configurations answer Responses only.
GPT-5.6, GPT-6 Sol and GPT-6 Luna require nonreasoning mode for
that endpoint's tools. Local profiles validate these combinations. Hosted
tools and reasoning summaries use Responses. Tool-returned media on Chat
Completions is carried in a following user message rather than a text-only
tool result.

## GPT-6.3 Astra

`openai:gpt-6.3-astra` is OpenAI's flagship since December 11, 2026. It has a
1,050,000-token context with up to 922,000 input and 128,000 output tokens,
takes reasoning effort `:low` through `:max`, and follows the GPT-6.2 request
rules below: system messages go out as `developer` messages, sampling controls
and `:none` effort are rejected, and tools need Responses. It has no Pro
reasoning mode, no Flex and no Ultrafast, and Chat Completions takes no
`stop:`. BeamWeaver rejects `reasoning: %{mode: "pro"}` and
`service_tier: :flex` or `:ultrafast` before the request.
[GPT-6.3 Astra](https://developers.openai.com/api/docs/models/gpt-6.3-astra)

Its Standard rates equal GPT-6.2 Astra's: $8.00 input, $0.40 cached input and
$40.00 output per million tokens, with $10.00 and $20.00 for 30-minute and
12-hour cache writes. Above 272,000 input tokens the whole request costs
$16.00, $0.80 and $60.00. Batch costs 0.5× and Fast 2×.

Three Responses features are GPT-6.3 Astra's alone.

**Audio.** An audio block is sent as an `input_audio` part, as a base64 data
URL or by the ID of a file uploaded to OpenAI. Audio bills as input tokens.

```elixir
alias BeamWeaver.Core.{ContentBlock, Message}

astra = BeamWeaver.Models.init_chat_model!("openai:gpt-6.3-astra")

question =
  Message.user([
    ContentBlock.audio(%{data: Base.encode64("placeholder audio bytes"), mime_type: "audio/mpeg"}),
    ContentBlock.audio(%{file_id: "file-abc123"}),
    ContentBlock.text("What is said in these recordings?")
  ])

{:ok, body} = BeamWeaver.OpenAI.ChatModel.request_body(astra, [question])

[%{"content" => [%{"type" => "input_audio", "audio_url" => "data:audio/mpeg;base64," <> _}, second, _text]}] =
  body["input"]

%{"type" => "input_audio", "file_id" => "file-abc123"} = second
```

Raw PCM also names its sample rate: put `sample_rate: 16_000` in the block's
metadata with `mime_type: "audio/pcm"`. A recording can run 20 minutes.
[Audio understanding](https://developers.openai.com/api/docs/guides/audio-understanding)

**Video.** `BeamWeaver.OpenAI.ToolCalling.video_read/1` declares the video
understanding tool. Reference each video in the user message with an
`input_video_reference` part that names the same execution mode:
`%{type: "input_video_reference", execution: "server", file_id: "file-abc123"}`.
The call and result items are kept on the reply and sent back with the next
turn.

To keep the video in your own storage, give the agent
`BeamWeaver.OpenAI.ToolCalling.client_video_tools/1`. It declares `video_read`
in client execution and adds two tools: the model's metadata requests call
`metadata:` and its read requests call `read:`, and the results go back as
the matching video output items.

```elixir
alias BeamWeaver.Core.Message
alias BeamWeaver.OpenAI.ToolCalling

video_tools =
  ToolCalling.client_video_tools(
    metadata: fn %{"video_id" => _id}, _opts ->
      %{duration_seconds: 12, width: 1920, height: 1080, source_fps: 30, has_audio: false}
    end,
    read: fn %{"video_id" => _id, "start_seconds" => from, "end_seconds" => _to}, _opts ->
      # Sample the frames the request asks for and return them as data URLs.
      %{frames: [%{timestamp_seconds: from, image_url: "data:image/jpeg;base64,AAAA"}]}
    end
  )

astra = BeamWeaver.Models.init_chat_model!("openai:gpt-6.3-astra")
reference = %{type: "input_video_reference", execution: "client", video_id: "checkout"}
question = Message.user([reference, %{type: :text, text: "When does the price change?"}])

{:ok, body} = BeamWeaver.OpenAI.ChatModel.request_body(astra, [question], tools: video_tools)
[%{"type" => "video_read", "execution" => "client"}] = body["tools"]
```

Pass the tools to `BeamWeaver.Agent.build/1` with the model and the agent
answers each read until the model replies. `read:` receives `"modalities"`,
`"frames"` (with `"fps"`, `"size"` and an optional `"crop"`) and
`"compression"` as well. Return frames in increasing timestamp order and one
audio clip as `audio: %{start_seconds: seconds, audio_url: data_url}` when
audio is asked for. Return a string to tell the model why a read is
unavailable.
[Video understanding](https://developers.openai.com/api/docs/guides/tools-video-understanding)

**Persistent reasoning** gives the model a goal and up to 24 hours per turn.
Pass `reasoning: %{experimental: %{persistent: %{deadline: "24h"}}}` with
`tools: [BeamWeaver.OpenAI.ToolCalling.clock()]`, leave the reasoning effort
unset, and repeat both on every continuation. The reply's `reasoning_deadline`,
`current_time_reminder` and clock items are kept and replayed in order. When
the deadline passes, the reply is incomplete with
`reasoning_deadline_exceeded`, which `BeamWeaver.Provider.Outcome` reports as
`:budget_exhausted`. It does not combine with `truncation:`, the
Conversations API or multi-agent.
[Persistent reasoning](https://developers.openai.com/api/docs/guides/persistent-reasoning)

## GPT-6.2 Astra and Sol

`openai:gpt-6.2-astra` and `openai:gpt-6.2-sol` support a 1,050,000-token
context with up to 922,000 input and 128,000 output tokens. Use reasoning effort
`:low` through `:max`. The profiles reject `:none`, `:minimal` and sampling
controls such as `temperature:`. Both endpoints reject Flex.

BeamWeaver sends system messages as `developer` messages in GPT-6.2 Responses
input. Put reusable instructions in the first system message. The
`instructions:` option applies to the current request and OpenAI appends it
after input. Preserve the order and content of earlier messages, tools and
reasoning items when continuing a conversation. Editing an earlier item can
cause OpenAI to drop subsequent reasoning items.
[GPT-6.2 migration guide](https://developers.openai.com/api/docs/guides/latest-model)

Standard rates are in USD per million tokens. OpenAI applies the long-context
rates to the entire request above 272,000 input tokens.

| API model | Input | Cached input | Output | 30m / 12h cache writes | Long-context input / cached input / output |
| --- | ---: | ---: | ---: | ---: | ---: |
| GPT-6.2 Astra | $8.00 | $0.40 | $40.00 | $10.00 / $20.00 | $16.00 / $0.80 / $60.00 |
| GPT-6.2 Sol | $2.00 | $0.10 | $10.00 | $2.50 / $5.00 | $4.00 / $0.20 / $15.00 |

Long-context cache writes cost twice the short-context rate. Batch costs 0.5×
Standard, Fast costs 2×, and Ultrafast costs 3× through February 28, 2027 and
6× starting March 1, Pacific time. [OpenAI API pricing](https://developers.openai.com/api/docs/pricing)

`openai:gpt-6.2-astra-law` is a separate Responses configuration that requires
Trusted Access approval. Its published Standard token rates match Astra
through at least December 31, 2026.
[Astra for Law release](https://openai.com/index/astra-law-6-2/), [Legal configuration pricing](https://developers.openai.com/api/docs/pricing#legal-model-configurations)

### Healthcare configurations

A Healthcare configuration pairs a model with a harness for clinical
questions. Add `-healthcare` to the model's ID:
`openai:gpt-6.3-astra-healthcare`, `gpt-6.2-astra-healthcare`,
`gpt-6.2-sol-healthcare`, `gpt-6-astra-healthcare`, `gpt-6.1-sol-healthcare`,
`gpt-6.1-terra-healthcare` and `gpt-6-luna-healthcare`. They answer Responses
only, for customers OpenAI finds eligible, and follow the request rules of the
model they are built on. Each bills at that model's token rates, as a
promotional price through at least December 31, 2026. To search OpenAI's index
of medical sources without the live web, pass
`BeamWeaver.OpenAI.ToolCalling.web_search(type: "web_search", external_web_access: false)`.
[Healthcare model configurations](https://help.openai.com/en/articles/20001656-healthcare-model-configurations-in-the-openai-api)

For asynchronous jobs on GPT-6.3 Astra, GPT-6.2 Astra, GPT-6.2 Sol, GPT-6.1 Terra or GPT-6 Luna,
build the request with `OpenAI.ChatModel.request_body/3` using
`background: true`, `service_tier: :default`, and
`background_options: %{completion_window: "2h"}` or `"8h"` for the window.
Submit it with `OpenAI.Client.responses/3` and use
`OpenAI.Client.retrieve_response/3` to poll the returned response ID. These
nonstreaming windows discount eligible Standard token rates by 30% and 40%.
[Background completion windows](https://developers.openai.com/api/docs/guides/background#use-discounted-completion-windows)

## GPT-6.1 Terra, Cyber, and Rosalind

- `openai:gpt-6.1-terra` supports Responses and Chat Completions with a
  1,050,000-token context, up to 922,000 input tokens and 128,000 output
  tokens. It supports effort `:none` through `:max` (excluding `:minimal`)
  and defaults to `:medium`. Use `:none` for sampling controls and
  Responses for tools. [GPT-6.1 Terra model specification](https://developers.openai.com/api/docs/models/gpt-6.1-terra)
- `openai:gpt-6-cyber` requires Daybreak Red and separate model approval and
  answers Responses only.
  Pass `access_programs: %{cyber: "daybreak_red"}` and your
  application's `safety_identifier:`. [Daybreak setup](https://developers.openai.com/api/docs/guides/daybreak#set-up-gpt-6-cyber)
- `openai:gpt-6-rosalind` is available through Responses to organizations
  approved for Rosalind Research. [OpenAI API changelog](https://developers.openai.com/api/docs/changelog)

Standard rates in USD per million tokens are listed below. Prompts over
272,000 input tokens use long-context rates for the entire request.

| API model | Input | Cached input | Output | Long-context input / cached input / output |
| --- | ---: | ---: | ---: | ---: |
| GPT-6.1 Terra | $1.00 | $0.05 | $5.00 | $2.00 / $0.10 / $7.50 |
| GPT-6-Cyber | $20.00 | $2.00 | $100.00 | $40.00 / $4.00 / $150.00 |
| GPT-6 Rosalind | $10.00 | $1.00 | $50.00 | $20.00 / $2.00 / $75.00 |

[OpenAI API pricing](https://developers.openai.com/api/docs/pricing)

## Daybreak on named models

OpenAI's **OpenAI Daybreak** catalog lists two current specialized Cyber
models. Their BeamWeaver IDs are `openai:gpt-6-cyber` and
`openai:gpt-5.6-cyber`. Both require Daybreak Red access. GPT-6 Cyber also
requires separate model approval. [OpenAI Daybreak catalog](https://developers.openai.com/api/docs/models/all) · [GPT-6 Cyber](https://developers.openai.com/api/docs/models/gpt-6-cyber) · [GPT-5.6 Cyber](https://developers.openai.com/api/docs/models/gpt-5.6-cyber)

### Models eligible for an access program

Choose the API model with `model` and the Daybreak program with
`access_programs.cyber`. For example, an approved Red project can select
either `gpt-6.2-sol` or `gpt-6.2-astra` with `daybreak_blue`. BeamWeaver
sends the chosen model ID unchanged. Selecting a program does not route
the request to a different model. [OpenAI Daybreak model matrix](https://developers.openai.com/api/docs/guides/daybreak)

| Named API models | Required organization approval | Value to send in Responses |
| --- | --- | --- |
| `gpt-6.3-astra`, `gpt-6.2-astra`, `gpt-6.2-sol`, `gpt-6.1-sol`, `gpt-6.1-terra`, `gpt-6-astra` | Red | `daybreak_blue` |
| `gpt-6-sol`, `gpt-6-luna`, `gpt-5.6-sol`, `gpt-5.6-terra`, `gpt-5.6-luna` | Blue or Red | `daybreak_blue` |
| `gpt-6-cyber` | Red plus separate model approval | `daybreak_red` |
| `gpt-5.6-cyber` | Red | `daybreak_red` |

Pass the selection at model construction or invocation. This example builds
a request locally so you can inspect both fields before sending it.

```elixir
alias BeamWeaver.Core.Message

sol = BeamWeaver.Models.init_chat_model!("openai:gpt-6.2-sol")

{:ok, body} =
  BeamWeaver.OpenAI.ChatModel.request_body(sol, [Message.user("Summarize this change.")],
    access_programs: %{cyber: :daybreak_blue}
  )

%{"model" => "gpt-6.2-sol", "access_programs" => %{"cyber" => "daybreak_blue"}} = body
```

The registry lists the documented program in `profile.extra[:access_program]`.
API use requires an approved organization and a named project with the
appropriate level enabled. Individual ChatGPT approval alone does not grant
API-key access. GPT-6 Cyber also requires an IP allowlist and, for
zero-retention projects, Private Safety Processing. Supply a stable,
pseudonymous end-user `safety_identifier:` for GPT-6 Cyber.
[Project setup and requirements](https://developers.openai.com/api/docs/guides/daybreak)

If the selection is omitted, GPT-6.2 Astra, GPT-6.2 Sol and GPT-6.1 Terra
default to standard safeguards. Other Blue-compatible models resolve the
default from project access. The named Cyber models default to Red.
OpenAI can return the effective program in
`reply.response_metadata[:access_programs]`. Use Responses for explicit
program selection. [Daybreak defaults](https://developers.openai.com/api/docs/guides/daybreak#understand-defaults-when-omitted)

### Pricing follows the model

For example, Standard short-context rates per million tokens for
`gpt-6.2-sol` are $2 input, $0.10 cached input and $10 output. For
`gpt-6.2-astra` they are $8, $0.40 and $40, even though both use the same
program value. For a pre-call estimate, pass the selected named profile to
`BeamWeaver.Models.UsageCost.calculate/3`. For a completed call, look up
`reply.response_metadata.model.model` (the served model), then pass its
profile and `reply.usage_metadata` to the calculator. Service tier, prompt
length, hosted tools and contract terms can affect the invoice.
GPT-5.6 Cyber and GPT-6 Cyber charge 2× the input rates and 1.5× the output
rate on the entire request above 272,000 input tokens, including cache writes
at the applicable input rate. [GPT-5.6 Cyber model details](https://developers.openai.com/api/docs/models/gpt-5.6-cyber)
[OpenAI API pricing](https://developers.openai.com/api/docs/pricing)

## Options

| Option | Meaning |
| --- | --- |
| `api:` | `:responses` or `:chat_completions` |
| `reasoning_effort:` / `reasoning:` | Model-supported effort and reasoning controls |
| `verbosity:` | Supported low/medium/high answer verbosity |
| `max_tokens:` | Native output-token cap |
| `service_tier:` | Provider processing tier |
| `store:` | Remote response storage policy |
| `use_previous_response_id:` | Continue eligible stored Responses replies |
| `prompt_cache_key:`, `prompt_cache_options:` | Prefix cache controls where supported |
| `metadata:` | Native OpenAI stored-response metadata |
| `endpoint:` | Full endpoint override |

Metadata is bounded to 16 string pairs with documented key/value limits.
Application trace labels use `trace_metadata:` instead. Unknown/unsupported
parameters fail locally. Sampling support depends on the model and reasoning
mode; do not copy temperature options indiscriminately between generations.

## Reasoning and continuation

Set only effort levels accepted by the selected profile. Returned reasoning
lives in content blocks and is excluded from `Message.text/1`. Preserve full
messages for replay. Reasoning can consume the output budget before visible
text, so choose token/time limits appropriate to the task.

GPT-6 Responses can accept configuration-update input blocks for supported
mid-conversation effort changes. Additional-tool input blocks can add tools
at a point in the conversation. These are native Responses features, not
portable chat options. A configuration update is carried in conversation
content; ordinary `reasoning_effort:` configures the model request itself.

With `use_previous_response_id`, BeamWeaver continues only compatible stored
replies. Other-provider replies and `store: false` replies remain full history.
Remote continuation does not replace your application's checkpoint ownership.

Configure reasoning effort for an actual call, and read only its visible answer:

```elixir
{:ok, reasoning} =
  BeamWeaver.Models.init_chat_model("openai:gpt-5.4-mini", reasoning_effort: :low, max_tokens: 512, timeout: 60_000)

{:ok, reply} = BeamWeaver.Core.ChatModel.invoke(reasoning, "What is 19 + 23? Give the result briefly.")
true = BeamWeaver.Core.Message.text(reply) =~ "42"
```

## Built-in tools

Hosted tools run on OpenAI's infrastructure. This call verifies a search item
in the actual response:

```elixir
{:ok, searched} =
  ChatModel.invoke(
    model,
    "Use web search to find the official Elixir programming language website. Return its URL.",
    tools: [BeamWeaver.OpenAI.ToolCalling.web_search()]
  )

true = byte_size(Message.text(searched)) > 0
true = Enum.any?(List.wrap(searched.content), &(Map.get(&1, :type) == :web_search_call))
```

Other helpers describe code interpreter, file search, image generation,
remote MCP and tool search. File search requires actual vector-store IDs;
remote MCP requires an actual server and its authorization/setup.

`apply_patch` and custom tools declare client actions. Your application must
execute requests and send results; adding the declaration does not implement
a file editor. Agent `tools` execute through BeamWeaver; native hosted tools
belong in model call options. See [Tools](../tools.md) and OpenAI's
[function-calling contract](https://developers.openai.com/api/docs/guides/function-calling).

## Prompt caching

Long eligible prefixes may be cached. `prompt_caching` derives a stable routing
key; explicit prompt-cache options are model-specific. Inspect actual
`input_token_details.cache_read` usage to establish a hit. Short examples can
return zero. [Caching](../caching.md) links a repeated-call example and explains
invalidation versus full-answer caching.

The agent declaration configures caching hints. Measure the returned cache-read count; this short call is not expected to force a cache hit:

```elixir
defmodule MyApp.CachedPolicyAgent do
  use BeamWeaver.Agent
  model "openai:gpt-5.4-mini", max_tokens: 128, timeout: 60_000
  system_prompt "Refunds take five business days. Answer briefly from this policy."
  prompt_caching true
end

{:ok, result} = MyApp.CachedPolicyAgent.invoke(%{messages: ["How long do refunds take?"]})
reply = List.last(result.messages)
true = byte_size(BeamWeaver.Core.Message.text(reply)) > 0
IO.inspect(get_in(reply.usage_metadata, [:input_token_details, :cache_read]) || 0, label: "Cached input tokens")
```

For Responses, use the `"30m"` or `"12h"` cache TTL where the model
supports it. When OpenAI reports writes for both TTLs, normalized usage
preserves each count and BeamWeaver prices them separately.
[OpenAI prompt caching](https://developers.openai.com/api/docs/guides/prompt-caching)

## Compact a conversation

The standalone compaction endpoint accepts the full current input window and
returns the next window. It is separate from graph checkpoints:

```elixir
client = BeamWeaver.OpenAI.Client.new(timeout: 120_000)
input = [%{"role" => "user", "content" => "Remember order A-1001 arrives Thursday. Acknowledge briefly."}]

{:ok, initial} =
  BeamWeaver.OpenAI.Client.responses(client, %{
    "model" => "gpt-5.4-mini",
    "input" => input,
    "max_output_tokens" => 128,
    "store" => false
  })

{:ok, compacted} =
  BeamWeaver.OpenAI.Client.compact(client, %{
    "model" => "gpt-5.4-mini",
    "input" => input ++ initial["output"]
  })

true = Enum.any?(compacted["output"], &(&1["type"] == "compaction"))

{:ok, continued} =
  BeamWeaver.OpenAI.Client.responses(client, %{
    "model" => "gpt-5.4-mini",
    "max_output_tokens" => 256,
    "input" => compacted["output"] ++ [%{"role" => "user", "content" => "Which order arrives on which day?"}]
  })

{:ok, continued_message} = BeamWeaver.OpenAI.Messages.response_to_message(continued)
true = Message.text(continued_message) =~ "A-1001"
true = String.downcase(Message.text(continued_message)) =~ "thursday"
```

Keep the complete returned output, including retained messages and opaque
compaction items. `Client.compact_response/4` can first retrieve the full
input/output of an accessible stored response. See OpenAI's
[compaction contract](https://developers.openai.com/api/docs/guides/compaction).

## Embeddings

```elixir
{:ok, embeddings} = BeamWeaver.Models.init_embeddings("openai:text-embedding-3-small", dimensions: 512)
{:ok, vector} = BeamWeaver.Core.EmbeddingModel.embed_query(embeddings, "When will my refund arrive?")
512 = length(vector)
true = Enum.all?(vector, &is_number/1)
```

Use the same dimensions/model for documents and queries. [Retrieval](../retrieval.md)
checks relevance with real embeddings; [Storage](../storage.md) covers pgvector.

## Decisions

GPT-6 Luna answers typed questions through the Decisions API.

```elixir
alias BeamWeaver.OpenAI.Decisions.Question
{:ok, decision_model} = BeamWeaver.Models.init_decision_model("openai:gpt-6-luna", timeout: 60_000)

{:ok, response} =
  BeamWeaver.Core.DecisionModel.invoke(decision_model, %{
    state: "Checkout crashes for every customer. Nobody can pay.",
    questions: %{
      team:
        Question.choice(
          instructions: "Which team owns fixing this software outage?",
          choices: %{"engineering" => "Software failures and outages", "billing" => "Invoice corrections"}
        )
    }
  })

"engineering" = response.answers["team"].choice
```

Predicate questions return a probability. Choice questions return the
choice, confidence, and probabilities. Score questions return an expected
zero-based level. Handle refusals explicitly. A request can contain up to
400 questions. Set `state: {:input_json, data}` to send a map or an array
of maps as native JSON evidence. Use a list of text and image blocks in a question's
`instructions:` to attach images to that question. Pass
`prompt_cache_key:` and `prompt_cache_options:` to control caching for shared
evidence. [OpenAI Decisions API](https://developers.openai.com/api/docs/guides/decisions)

Predicate and score questions share the same typed decision request. Their fields differ from the choice result above:

```elixir
{:ok, assessment} =
  BeamWeaver.Core.DecisionModel.invoke(decision_model, %{
    state: "Checkout is completely broken for every customer. Nobody can buy anything.",
    questions: %{
      urgent: Question.predicate(instructions: "Is this an urgent service outage?"),
      severity:
        Question.score(
          instructions: "Rate how much purchasing is affected.",
          levels: ["Not affected", "Partly affected", "Completely blocked"]
        )
    }
  })

IO.inspect(assessment.answers, label: "Typed predicate and score answers")
true = assessment.answers["urgent"].probability > 0.5
true = assessment.answers["severity"].score > 1.5
```

## Images and moderation

Image generation is a separate endpoint. This verifies returned bytes rather
than treating a successful response tuple as an image:

```elixir
{:ok, response} = BeamWeaver.OpenAI.generate_image("A plain red square on a white background", size: "1024x1024")
[%{"b64_json" => encoded} | _] = response["data"]
{:ok, bytes} = Base.decode64(encoded)
true = byte_size(bytes) > 1_000
```

`generate_image/2` accepts `size:`, `quality:`, `background:`, `output_format:`,
`output_compression:`, `n:`, `moderation:` and `safety_identifier:`. Legacy
`response_format:`, `style:` and `user:` fields are passed through where the
selected image model supports them.

Select `model: "gpt-image-2.6-sunburst"` or `model: "gpt-image-2.6-flare"` to
use GPT-Image-2.6. Both accept `complexity: :low`, `:medium`, or `:high`
and generate SVG or animated GIF when requested with `output_format:`.
For GIFs, set `frame_count:` and `frame_duration_ms:` on generation or edit calls.
For projects with SVG model selection, pass the authoring model in
`svg: %{model: model_id}`. OpenAI bills SVG authoring at that model's
token rates in addition to the reference image. Generation traces record
that author usage separately in `metadata.svg_usage`. [Image generation API reference](https://developers.openai.com/api/reference/resources/images/methods/generate)

For edits, call `BeamWeaver.OpenAI.edit_image/3` with a prompt and a list of
`%{image_url: url}` or `%{file_id: id}` references. An image URL can also
be a base64 data URL. Use `mask:` or `markup:` with an image reference to
guide the edit. GIF is available for edits and generation.
[Image edits API reference](https://developers.openai.com/api/reference/resources/images/methods/edit)

For both 2.6 models, text input costs $5 per million tokens, or $1.25 when
cached. Image input costs $8 per million tokens, or $2 when cached. Image
output costs $30 per million tokens. [OpenAI API pricing](https://developers.openai.com/api/docs/pricing)

`OpenAIModeration` middleware checks configured input/output text through the
moderation endpoint. It is separate from tool authorization and stream
redaction; [Guardrails](../guardrails.md) explains those boundaries.

## Models

The table lists checked-in model profiles. A dash indicates a limit that is inapplicable or unrecorded.

| Model | Input / output tokens | Operations and capabilities |
| --- | --- | --- |
| `openai:chat-latest` | 272,000 / 128,000 | chat; text, image, PDF; tools; structured output |
| `openai:gpt-5.4` | 1,050,000 / 128,000 | chat; text, image, PDF; tools; structured output; reasoning |
| `openai:gpt-5.4-mini` | 272,000 / 128,000 | chat; text, image, PDF; tools; structured output; reasoning |
| `openai:gpt-5.4-pro` | 1,050,000 / 128,000 | chat; text, image, PDF; tools; structured output; reasoning |
| `openai:gpt-5.5` | 1,050,000 / 128,000 | chat; text, image, PDF; tools; structured output; reasoning |
| `openai:gpt-5.5-pro` | 1,050,000 / 128,000 | chat; text, image, PDF; tools; structured output; reasoning |
| `openai:gpt-5.6-cyber` | 272,000 / 128,000 | chat; text, image, PDF; tools; structured output; reasoning |
| `openai:gpt-5.6-luna` | 922,000 / 128,000 | chat; text, image, PDF; tools; structured output; reasoning |
| `openai:gpt-5.6-sol` | 922,000 / 128,000 | chat; text, image, PDF; tools; structured output; reasoning |
| `openai:gpt-5.6-terra` | 922,000 / 128,000 | chat; text, image, PDF; tools; structured output; reasoning |
| `openai:gpt-6-astra` | 922,000 / 128,000 | chat; text, image, PDF; tools; structured output; reasoning |
| `openai:gpt-6-astra-healthcare` | — / — | chat; text; reasoning |
| `openai:gpt-6-astra-law` | — / — | chat; text; reasoning |
| `openai:gpt-6-cyber` | 922,000 / 128,000 | chat; text, image, PDF; tools; structured output; reasoning |
| `openai:gpt-6-luna` | 922,000 / 128,000 | chat, decision; text, image, PDF; tools; structured output; reasoning |
| `openai:gpt-6-luna-healthcare` | — / — | chat; text; reasoning |
| `openai:gpt-6-rosalind` | — / — | chat; text; reasoning |
| `openai:gpt-6-sol` | 922,000 / 128,000 | chat; text, image, PDF; tools; structured output; reasoning |
| `openai:gpt-6.1-sol` | 922,000 / 128,000 | chat; text, image, PDF; tools; structured output; reasoning |
| `openai:gpt-6.1-sol-healthcare` | — / — | chat; text; reasoning |
| `openai:gpt-6.1-terra` | 922,000 / 128,000 | chat; text, image, PDF; tools; structured output; reasoning |
| `openai:gpt-6.1-terra-healthcare` | — / — | chat; text; reasoning |
| `openai:gpt-6.2-astra` | 922,000 / 128,000 | chat; text, image, PDF; tools; structured output; reasoning |
| `openai:gpt-6.2-astra-healthcare` | — / — | chat; text; reasoning |
| `openai:gpt-6.2-astra-law` | — / — | chat; text; reasoning |
| `openai:gpt-6.2-sol` | 922,000 / 128,000 | chat; text, image, PDF; tools; structured output; reasoning |
| `openai:gpt-6.2-sol-healthcare` | — / — | chat; text; reasoning |
| `openai:gpt-6.3-astra` | 922,000 / 128,000 | chat; text, image, PDF, audio; tools; structured output; reasoning |
| `openai:gpt-6.3-astra-healthcare` | — / — | chat; text; reasoning |
| `openai:gpt-image-2.5-flare` | — / — | image; text, image |
| `openai:gpt-image-2.5-flare-2026-09-08` | — / — | image; text, image |
| `openai:gpt-image-2.5-sunburst` | — / — | image; text, image |
| `openai:gpt-image-2.5-sunburst-2026-09-08` | — / — | image; text, image |
| `openai:gpt-image-2.6-flare` | — / — | image; text, image |
| `openai:gpt-image-2.6-sunburst` | — / — | image; text, image |
| `openai:gpt-rosalind-discovery` | — / — | chat; text; reasoning |
| `openai:gpt-rosalind-research` | — / — | chat; text; reasoning |
| `openai:text-embedding-3-large` | 8,191 / — | embedding; text |
| `openai:text-embedding-3-small` | 8,191 / — | embedding; text |


Deprecated model IDs are excluded from the supported registry. Choose a
current model before invoking. [OpenAI deprecation notices](https://developers.openai.com/api/docs/deprecations)

Profiles include aliases and access-controlled models; account access is not
implied. Azure routing and OpenAI managed-agent resources are outside this
integration. The operations described on this page are the implemented
integration; other OpenAI services require their own client integration.

## Further reading

Use [Testing](../testing.md) for scripted model behavior and replay. The examples above use the native endpoints described alongside each operation.
