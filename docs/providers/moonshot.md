# Moonshot (Kimi)

Moonshot's Kimi integration exposes Chat Completions, K3 series Responses,
and Chat Completions token estimation. Thinking controls, forced tool
choice, and structured output vary by model and endpoint.

## Setup and first request

```elixir
import Config
config :beam_weaver, :moonshot, api_key: System.get_env("MOONSHOT_API_KEY") || System.fetch_env!("KIMI_API_KEY")
```

Place configuration in your application's runtime file, then run:

```elixir
alias BeamWeaver.Core.{ChatModel, Message}

{:ok, model} =
  BeamWeaver.Models.init_chat_model("moonshot:kimi-k3.1-pro",
    reasoning_effort: :low,
    max_tokens: 512,
    timeout: 120_000
  )

{:ok, reply} = ChatModel.invoke(model, "Explain parcel tracking in one sentence.")
true = byte_size(Message.text(reply)) > 0
true = reply.usage_metadata.total_tokens > 0
```

Use `moonshot:` explicitly. Long reasoning tasks need appropriate provider
and whole-run timeouts. Preserve full returned messages for subsequent tool rounds.

## Model-specific behavior

K3 always reasons. Set `reasoning_effort:` to `:low`, `:high` or `:max`
(the default). It supports required tool choice and dynamic tool loading.

Moonshot cuts a non-streaming request at 900 seconds and still bills it, so
stream long generations and set `timeout:` to match. Sampling values are fixed
for these profiles; unsupported temperature/top-p
values fail locally. `max_tokens:` maps to the native completion budget.
`base_url:` chooses the native root/gateway. Request metadata is unsupported;
use `trace_metadata:` for application tracing. `logprobs:`, `top_logprobs:`
and `prediction:` pass through to Chat Completions.

## Responses

Select `api: :responses` in `Models.init_chat_model/2` with
`moonshot:kimi-k3.1-pro`, `moonshot:kimi-k3.1-pro-highspeed`, or
`moonshot:kimi-k3`. Each request takes the full history. Keep the returned
assistant messages, including reasoning and tool calls, and pass them
back with any tool results. Pass `reasoning_effort:` and
`prompt_cache_options:` as on Chat Completions.

Use `BeamWeaver.Moonshot.Tools.responses_web_search/1` for hosted web
search. Pass `include: ["web_search_call.action.sources"]` for source
pages, or include `"web_search_call.results"` for image search results.
Each search the hosted tool runs costs $0.005.
Kimi Responses takes `tool_choice: :auto`, inline images, and native
JSON-schema output. [Kimi Responses API](https://platform.kimi.ai/docs/api/responses)

## Tools on K3

A function name starts with a letter or underscore and continues with up to
127 letters, digits, underscores or hyphens. Other names fail before the
request.

Dynamic tool messages add tools partway through a conversation. This example
checks the returned call and executes it locally:

```elixir
tool =
  BeamWeaver.Core.Tool.from_function!(
    name: "delivery_day",
    description: "Read the delivery day for an order.",
    input_schema: %{
      "type" => "object",
      "properties" => %{"order_id" => %{"type" => "string"}},
      "required" => ["order_id"]
    },
    handler: fn %{"order_id" => "A-1001"}, _ -> {:ok, "Thursday"} end
  )

{:ok, k3} = BeamWeaver.Models.init_chat_model("moonshot:kimi-k3", max_tokens: 4_096, timeout: 120_000)
messages = [Message.user("Call delivery_day for A-1001."), BeamWeaver.Moonshot.Tools.dynamic_message([tool])]
{:ok, requested} = ChatModel.invoke(k3, messages)
[call] = requested.tool_calls
"delivery_day" = call.name
%{"order_id" => "A-1001"} = call.args
{:ok, result} = BeamWeaver.Core.Tool.invoke(tool, call)
"Thursday" = Message.text(result)
```

Use ordinary agent tools for a static tool set. Hosted web search uses the Responses API.

## Request signatures

A request signature proves that the Kimi API itself accepted a request for
the model you named, rather than an intermediary answering with another one.
Pass a random nonce as `request_nonce:` and the reply's
`response_metadata.request_signature` holds the nonce, the timestamp and
signature Kimi answered with, and the model. `Client.verify_signature/3` asks
Kimi whether they are genuine:

```elixir
alias BeamWeaver.Moonshot.Client

nonce = Client.request_nonce()
{:ok, signed} = ChatModel.invoke(k3, "Reply with the word ready.", request_nonce: nonce)

{:ok, %{"valid" => true}} = Client.verify_signature(Client.new(), signed.response_metadata.request_signature)
```

It works on Chat Completions and Responses. Kimi keeps no record of nonces,
so the same values verify again. A valid signature says the request was
accepted, not that its reply is complete.
[Verify Request Signature](https://platform.kimi.ai/docs/api/signatures-verify)

## Structured output and caching

K3 uses JSON Schema response formats. The schema-tool strategy can force
a call only where the model permits it. See
[Structured Output](../structured_output.md) for the validation boundary.

`prompt_caching` supplies a prompt cache key. Hits are observed through
`usage_metadata.input_token_details.cache_read`, not guaranteed by configuration.
K3 also accepts `prompt_cache_options: %{mode: "implicit", ttl: "1h"}`; the
default TTL is `"5m"`. Cache writes are reported separately from reads, with
TTL breakdowns retained from response headers for billing.

## Images and video

Use inline data URLs or `ms://` references from actual Moonshot uploads.
Arbitrary remote media URLs are not accepted by this integration. From a
checkout with the bundled fixtures, or save [the video](../assets/fixtures/red-square.mp4)
as `examples/fixtures/red-square.mp4` in your application:

```elixir
alias BeamWeaver.Core.ContentBlock

question =
  Message.user([
    ContentBlock.text("What single colour fills this video?"),
    ContentBlock.video(url: "data:video/mp4;base64," <> Base.encode64(File.read!("examples/fixtures/red-square.mp4")))
  ])

{:ok, reply} = ChatModel.invoke(k3, [question])
true = reply |> Message.text() |> String.downcase() |> String.contains?("red")
```

The videos of one request can run 500 seconds in total, and a video kept in
earlier messages counts again on each later request.
Images returned by tools are carried in a following user message alongside
the textual tool result. PDF/file inputs are not supported. Token estimates
use `Moonshot.ChatModel.count_tokens/3`. Files, Batch and Balance management
require Moonshot's API outside this wrapper.

## Models

Limits are local profile data. A dash means not applicable or not recorded,
not an unlimited allowance.

| Model | Input / output tokens | Operations and capabilities |
| --- | --- | --- |
| `moonshot:kimi-k3` | 1,048,576 / 1,048,576 | chat; text, image, video; tools; structured output; reasoning |
| `moonshot:kimi-k3.1-pro` | 1,048,576 / 1,048,576 | chat; text, image, video; tools; structured output; reasoning |
| `moonshot:kimi-k3.1-pro-highspeed` | 1,048,576 / 1,048,576 | chat; text, image, video; tools; structured output; reasoning |


Profiles describe local compatibility. Pin the model you have validated and
review replacement guidance for discontinued identifiers; changing a model
is an application decision, not a silent compatibility fallback.

K3.1 Pro is the default. Its input, cached input, and output rates are
$2, $0.20, and $10 per million tokens. Highspeed costs $4, $0.20, and $20.
Cache writes cost $2/$4 for Pro and $4/$8 for Highspeed at 5-minute and
1-hour retention respectively. Both models have a 1,048,576-token window.
K2.6 and K2.7 are excluded from BeamWeaver during their provider phaseout.
Choose a K3 model and remove the K2 thinking toggle when migrating. [Kimi model lifecycle](https://platform.kimi.ai/docs/models)

## Further reading

The official [Kimi tool-call guide](https://platform.kimi.ai/docs/guide/use-kimi-api-to-complete-tool-calls) describes native tool rounds. [Testing](../testing.md) covers deterministic application tests.
