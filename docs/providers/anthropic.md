# Anthropic

Use Claude through Anthropic's Messages API. BeamWeaver preserves native
thinking and server-tool blocks for continuation and supports structured
answers, caching, token counting and supported compaction requests.

## Setup and first request

```elixir
import Config
config :beam_weaver, :anthropic, api_key: System.fetch_env!("ANTHROPIC_API_KEY")
```

Save configuration in your runtime file, then run:

```elixir
alias BeamWeaver.Core.{ChatModel, Message}
{:ok, model} = BeamWeaver.Models.init_chat_model("anthropic:claude-haiku-4-5", max_tokens: 512, timeout: 60_000)
{:ok, reply} = ChatModel.invoke(model, "Explain parcel tracking in one sentence.")
true = byte_size(Message.text(reply)) > 0
true = reply.usage_metadata.total_tokens > 0
```

Use the same identifier in an agent module. Set explicit output/time budgets;
the provider's maximum output is usually excessive for a short application task.

## Cyber Verification Program

Use your configured `ANTHROPIC_API_KEY` for every Claude model your workspace
can access. Select a Cyber model by its native ID, for example
`BeamWeaver.Models.init_chat_model!("anthropic:claude-mythos-5-2")`.

| Model family | Native IDs in the current program |
| --- | --- |
| Mythos | `claude-mythos-5-2`, `claude-mythos-5-1` |
| Opus | `claude-opus-5-6`, `claude-opus-5-5` |
| Sonnet | `claude-sonnet-5-6`, `claude-sonnet-5-5` |

These profiles expose `profile.extra[:access_program] == :cyber_verification`.
Anthropic assigns access by workspace. An entry in the Models API establishes
catalog visibility. A successful Messages call verifies inference for that ID.
The workspace's program tier is managed in Claude Console, and the tier
decides which credentials work. Red Team Access and Specialized Access need
API keys turned off. Defense Access allows only API keys that expire within
seven days until February 28, 2027, and no API keys after that date.
[Anthropic Cyber Verification Program](https://support.claude.com/en/articles/14604842-cyber-verification-program)

To recheck the six IDs through BeamWeaver, export `ANTHROPIC_API_KEY` for an approved workspace
and run `mix test --only anthropic_cyber_live test/beam_weaver/anthropic/cyber_live_test.exs`.

### Cyber workspace pricing

Anthropic publishes one direct Messages API token schedule per model. Mythos 5.2 and 5.1 have
the same token prices as Fable 5.2 and 5.1 respectively. The table shows
global Standard USD per million tokens, including the earlier program models,
as checked on December 23, 2026. [Claude API pricing](https://platform.claude.com/docs/en/about-claude/pricing) · [Mythos 5.2](https://platform.claude.com/docs/en/models/mythos-5-2/overview) · [Mythos 5.1](https://platform.claude.com/docs/en/models/mythos-5-1/overview)

| Claude model | Uncached input | Output | Cache read | 5-minute write | 1-hour write |
| --- | ---: | ---: | ---: | ---: | ---: |
| Mythos 5.2 | $8 | $40 | $0.20 | $10 | $16 |
| Mythos 5.1 | $10 | $50 | $0.25 | $12.50 | $20 |
| Opus 5.6 and 5.5 | $4 | $20 | $0.20 | $5 | $8 |
| Sonnet 5.6 and 5.5 | $2 | $10 | $0.10 | $2.50 | $4 |
| Opus 5, 4.8 and 4.7 | $5 | $25 | $0.50 | $6.25 | $10 |
| Sonnet 5 | $2 | $10 | $0.20 | $2.50 | $4 |

`BeamWeaver.Models.UsageCost.calculate/3` accepts native Anthropic usage
and normalized BeamWeaver usage. Use the profile of the model that served
the reply. Cache reads and both write lifetimes are each charged once.
The ten models above use standard token rates across the 1M context window.
Batch usage receives the published 50% discount. Fast mode runs on Fable 5.2,
Mythos 5.2 and Opus 5.5, and as a research preview on Opus 5, where BeamWeaver
adds the `fast-mode-2026-02-01` header for `speed: :fast`. Anthropic removed
it from Opus 4.8, 4.7 and 4.6. An estimate uses the delivered `usage.speed`
and the model's Fast rate. Pass
`inference_geo: :us` to the calculator when the request or workspace
required US-only routing (1.1×). Hosted tools and negotiated terms can affect
the invoice. [Processing and caching rates](https://platform.claude.com/docs/en/about-claude/pricing)

## Thinking and effort

Budget-based thinking and adaptive thinking are different model contracts.
Haiku 4.5 and some earlier models accept enabled thinking with a token budget;
newer families use adaptive thinking and supported effort levels. Some current
models cannot disable thinking. Profiles expose accepted combinations.

Preserve full returned messages, including signatures and native thinking
blocks, across tool rounds. `Message.text/1` is for display, not lossless history.
Reasoning and visible answer tokens both affect the requested output budget.

For a model with a thinking budget, configure the budget and make an actual request:

```elixir
defmodule MyApp.SupportAgent do
  use BeamWeaver.Agent

  model "anthropic:claude-sonnet-4-6", thinking: %{type: :enabled, budget_tokens: 4_096}, timeout: 120_000
  system_prompt "You are Acme's support agent."
end

{:ok, result} = MyApp.SupportAgent.invoke(%{messages: ["Reply with the word ready."]})
true = byte_size(result.messages |> List.last() |> BeamWeaver.Core.Message.text()) > 0
```

For adaptive thinking models, choose an effort level accepted by that model:

```elixir
defmodule MyApp.SupportAgent do
  use BeamWeaver.Agent

  model "anthropic:claude-opus-5-5", reasoning_effort: :high, timeout: 120_000
  system_prompt "You are Acme's support agent."
end

{:ok, result} = MyApp.SupportAgent.invoke(%{messages: ["Reply with the word ready."]})
true = byte_size(result.messages |> List.last() |> BeamWeaver.Core.Message.text()) > 0
```

To show progress while Claude thinks, stream with
`thinking: %{type: :adaptive, display: :titles}`. Reasoning blocks then hold
short status lines instead of a summary. BeamWeaver adds the beta header.
[Thinking titles](https://platform.claude.com/docs/en/build-with-claude/thinking/titles)

## Claude Opus 5.6 and Sonnet 5.6

`anthropic:claude-opus-5-6` and `anthropic:claude-sonnet-5-6` cost the same as
the 5.5 models and have the same 1,000,000-token context window and
128,000-token output cap. Both always think, default to medium effort and take
`tool_choice: :auto` or `:none`. Opus 5.6 needs 30-day data retention on your
Anthropic organization unless Anthropic has approved zero retention for it.
[What's new in Opus 5.6](https://platform.claude.com/docs/en/models/opus-5-6/whats-new-opus-5-6) ·
[Sonnet 5.6](https://platform.claude.com/docs/en/models/sonnet-5-6/whats-new-sonnet-5-6)

These models check that nothing before a returned thinking block has changed.
An agent whose system prompt, tools or earlier messages change between model
calls gets a 400 error that says the block is bound to a different
conversation. Keep them the same for the whole conversation, or let Anthropic
drop the affected blocks:

```elixir
{:ok, model} =
  BeamWeaver.Models.init_chat_model("anthropic:claude-sonnet-5-6",
    thinking: %{type: :adaptive, block_binding: %{prefix_mismatch_behavior: :drop_block}},
    max_tokens: 2_048,
    timeout: 120_000
  )

{:ok, reply} = ChatModel.invoke(model, "Reply with the word ready.")
true = byte_size(Message.text(reply)) > 0
```

With structured output or strict tools, a reply can end without ever matching
the schema (`schema_enforcement_failed`). BeamWeaver discards that reply, runs
none of its tool calls and returns a retryable `:server_error`, which
`ModelRetry` sends again.

Fast mode for Opus 5.6 is offered only on Google Cloud, so the Claude API
rejects `speed: :fast`. Batches stay at 128,000 output tokens.

## Claude Fable 5.2 and Mythos 5.2

Use `anthropic:claude-fable-5-2` or `anthropic:claude-mythos-5-2`. Mythos 5.2
requires an organization verified by Anthropic. Both have a shared
1,000,000-token context window and a 128,000-token output cap. Adaptive thinking
is always on and defaults to high effort. Omit sampling controls and use
`tool_choice: :auto` or `:none`.

Preserve the exact prefix for returned thinking blocks, including the system
prompt, tool definitions, and earlier messages. For computer use, declare
`computer_toolset_20260801`. When either model is the executor, the advisor
must be Fable 5.2 or Mythos 5.2. [Model and migration details](https://platform.claude.com/docs/en/models/fable-5-2/whats-new-fable-5-2)

Both models cost $8 per million input tokens, $40 per million output tokens,
and $0.20 per million cached input tokens. Cache writes cost $10 for five
minutes or $16 for one hour per million tokens. Batch input and output cost
$4 and $20. Fast mode input and output cost $16 and $80.
[Claude API pricing](https://platform.claude.com/docs/en/about-claude/pricing)

## Options

| Option | Purpose |
| --- | --- |
| `max_tokens:` | Output cap; max_output_tokens is an alias |
| `thinking:` | Budgeted/adaptive/disabled mode where supported |
| `reasoning_effort:` / `effort:` | Profile-supported effort |
| `cache_control:` | Prefix cache marking |
| `stop_sequences:` / `stop:` | Stop text |
| `temperature:`, `top_p:`, `top_k:` | Only combinations accepted by the model |
| `metadata:` | Anthropic's native opaque user_id field |
| `betas:` | Additional beta headers; required supported-feature headers are added automatically |
| `billing_policy:` | Linked billing: `:user_profile` bills the customer named by `user_profile_id:`, `:self` bills you |
| `speed:` | `:fast` on the models that offer Fast mode |
| `base_url:`, `endpoint:` | Native root or Messages endpoint override |

Native metadata accepts user_id rather than arbitrary application fields.
Use trace metadata for your own labels. Adaptive-model sampling and manual
thinking-budget restrictions are validated before HTTP execution. Claude 4.7
and later models take `temperature` and `top_p` only at their defaults (`1`
and `0.99`) and never both, and Claude 4.6 and later reject a conversation
that ends with an assistant turn.

`billing_policy:` adds the `user-profiles-billing-2026-10-01` header and is
sent as Anthropic's `billing_policy` object. Linked billing requests
authenticate as your operator service account.
[Linked billing](https://platform.claude.com/docs/en/manage-claude/oauth-apps/linked-billing/link-and-bill-a-customer)

## API version and Message Threads

BeamWeaver uses Anthropic API version `2023-06-01` by default. Set
`anthropic_version: "2026-10-21"` to use the newer contract. BeamWeaver
rejects sampling controls, direct document blocks in assistant messages,
and citations on user text for this version. User documents and assistant
citations are valid. [Anthropic API migration](https://platform.claude.com/docs/en/api/migration-2026-10-21)

Start a provider-hosted thread by passing `thread: :create` to
`ChatModel.invoke/3` with the history and any system instructions and tools.
To continue, pass `thread: {:continue, reply.id}` and only the new messages
or tool results. Keep the fixed request settings and omit system messages
and tool declarations when continuing. BeamWeaver adds the Message Threads
beta header to each request.

For streaming, wait for the final message before using its ID. An empty
message list resumes a turn that stopped with `pause_turn`. Each response
ID can be continued once. Keep the full history in your application. If
Anthropic returns `thread_not_found`, or a lost response prevents you from
getting the latest ID, replay the history with `thread: :create`. Threads
expire after five minutes of inactivity. Thread requests bypass local response
caching so every turn reaches Anthropic. Count tokens and compact using the
full conversation outside the thread. [Anthropic Message Threads](https://platform.claude.com/docs/en/build-with-claude/message-threads)

## Server tools

This call asks for a hosted search and checks the returned server-tool record:

```elixir
{:ok, search_model} =
  BeamWeaver.Models.init_chat_model("anthropic:claude-sonnet-4-6", max_tokens: 1_024, timeout: 120_000)

{:ok, searched} =
  ChatModel.invoke(
    search_model,
    "Use web search to find the official Elixir programming language website and return its URL.",
    tools: [BeamWeaver.Anthropic.Tools.web_search()]
  )

true = byte_size(Message.text(searched)) > 0
true = Enum.any?(List.wrap(searched.content), &(Map.get(&1, :type) == :server_tool_call))
```

Hosted helpers include search/fetch, code execution, tool search, MCP toolsets
and advisor declarations where the selected model supports them. Preserve
server results unchanged for later requests.

An MCP tool can return images when the request carries the
`mcp-client-2026-11-21` header. Pass `betas: ["mcp-client-2026-11-21"]` and
BeamWeaver sends it as the only MCP connector header, as Anthropic requires.
Keep passing it while the conversation holds an `mcp_tool_result` with an
image. [MCP connector](https://platform.claude.com/docs/en/agents-and-tools/mcp-connector)

Bash, text editor, memory and computer declarations are **client tools**.
Your application must implement their execution loop. Computer use also
requires display dimensions and a model-compatible tool revision; a declaration
alone does not control a desktop. The helper defaults and current revisions
are documented in `BeamWeaver.Anthropic.Tools`.

For BeamWeaver-managed actions, use [Tools](../tools.md),
[Filesystem](../filesystem.md) and [Sandboxes](../sandboxes.md).

## Async tools

A slow tool can answer right away and deliver its result later. Declare
`BeamWeaver.Anthropic.Tools.wait/1` next to your tools, and answer the call
with a tool message whose `status:` is `:running`. Claude keeps working and
calls `wait` when it has nothing else to do. Answer that call when a result
arrives, and send the late result in the same message under the original
tool call ID:

```elixir
alias BeamWeaver.Anthropic.Tools
alias BeamWeaver.Core.Message
alias BeamWeaver.Core.Messages.ToolCall

run_tests = %{name: "run_tests", description: "Runs the test suite.", input_schema: %{"type" => "object"}}
model = BeamWeaver.Anthropic.ChatModel.new(model: "claude-opus-5-5")

history = [
  Message.user("Run the tests and summarize the failures."),
  Message.assistant("", tool_calls: [%ToolCall{id: "toolu_01", name: "run_tests", args: %{}}]),
  Message.tool("Started job 12. The tests are still running.", tool_call_id: "toolu_01", status: :running)
]

{:ok, body} =
  BeamWeaver.Anthropic.ChatModel.request_body(model, history,
    tools: [run_tests, Tools.wait(max_wait_seconds: 600)]
  )

[%{"status" => "running", "tool_use_id" => "toolu_01"}] = List.last(body["messages"])["content"]
```

A running result is sent with `status` and without `is_error`, which
Anthropic does not accept together. Keep the wait tool in every later request
of the conversation. Claude can end its turn while a call is still running,
so a loop that stops at `end_turn` must still deliver the result. Async tools
work with your own tools on Fable and Mythos 5 and later, Opus 4.8 and later,
Sonnet 5 and later, and Haiku 5.5. BeamWeaver rejects the wait tool and
running results on other models, a running result without the wait tool, and
on-demand compaction of a conversation that holds a running result. Batches do
not take them. [Async tools](https://platform.claude.com/docs/en/agents-and-tools/tool-use/async-tools)

## Structured output

Use `response_schema` in an agent or direct `response_format:` with a supported
model. The request builder closes object schemas for the native contract while
preserving optional fields. Local answer validation has a narrower scope than
full JSON Schema; see [Structured Output](../structured_output.md).
Some newer Claude models allow only auto/none tool choice, so schema-tool
output cannot always be forced. On the others a forced tool choice works with
adaptive thinking, where the reply starts with the tool call, and is left out
with manual extended thinking (`thinking: %{type: :enabled}`).

## Prompt caching

Cache-control markers make eligible prefixes cacheable; provider length and
expiry requirements still apply. `prompt_caching true` marks agent instructions.
On direct requests, cache controls can mark the prefix or content blocks.
Inspect actual cache reads; a short successful call is not a verified hit.
[Caching](../caching.md) links the repeated-call example.

Mark a stable prefix and inspect actual cache usage over repeated provider calls. The complete policy text is inline:

```elixir
alias BeamWeaver.Core.{ChatModel, ContentBlock, Message}

policy =
  String.duplicate(
    "Refunds go to the original card within five business days. Opened goods require staff review.\n",
    180
  )

messages = [
  Message.user([ContentBlock.text(policy, %{cache_control: %{type: "ephemeral"}})]),
  Message.user("How long does a refund take?")
]

model = BeamWeaver.Models.init_chat_model!("anthropic:claude-haiku-4-5", max_tokens: 256, timeout: 120_000)

usage =
  for _ <- 1..2 do
    {:ok, reply} = ChatModel.invoke(model, messages)
    true = byte_size(Message.text(reply)) > 0
    Map.get(reply.usage_metadata, :input_token_details, %{})
  end

IO.inspect(usage, label: "Provider-reported prefix cache usage")
```

## Compaction

Supported Claude 5.5 models can return a provider-native compaction message.
Keep it unchanged when continuing:

```elixir
{:ok, compacting} = BeamWeaver.Models.init_chat_model("anthropic:claude-opus-5-5", max_tokens: 2_048, timeout: 120_000)
history = [Message.user("My order ID is A-1001."), Message.assistant("I will refer to order A-1001.")]

{:ok, summary} =
  ChatModel.invoke(compacting, history, compaction: %{type: :summarize, instructions: "Preserve the order ID."})

"compaction" = summary.status
{:ok, recalled} = ChatModel.invoke(compacting, [summary, Message.user("What is my order ID?")])
true = Message.text(recalled) =~ "A-1001"
```

Compaction cannot end on an unanswered tool call or combine incompatible
forced-tool/schema requests. This native operation is separate from
BeamWeaver's [agent context policy](../context_management.md) and
[application-owned compaction engine](../compaction_engine.md).

## Token counting

```elixir
{:ok, tokens} = BeamWeaver.Anthropic.ChatModel.count_tokens(model, "Check order A-1001.")
true = is_integer(tokens) and tokens > 0
```

Token counting is a provider request, not inference. It does not establish
that the model can complete your actual tool/answer workload.

## Models

Limits are local profile data. A dash means not applicable or not recorded,
not an unlimited allowance.

| Model | Input / output tokens | Operations and capabilities |
| --- | --- | --- |
| `anthropic:claude-fable-5` | 1,000,000 / 128,000 | chat; text, image, PDF; tools; structured output; reasoning |
| `anthropic:claude-fable-5-1` | 1,000,000 / 128,000 | chat; text, image, PDF; tools; structured output; reasoning |
| `anthropic:claude-fable-5-2` | 1,000,000 / 128,000 | chat; text, image, PDF; tools; structured output; reasoning |
| `anthropic:claude-haiku-4-5` | 200,000 / 64,000 | chat; text, image, PDF; tools; structured output; reasoning |
| `anthropic:claude-haiku-4-5-20251001` | 200,000 / 64,000 | chat; text, image, PDF; tools; reasoning |
| `anthropic:claude-haiku-5-5` | 1,000,000 / 128,000 | chat; text, image, PDF; tools; structured output; reasoning |
| `anthropic:claude-mythos-5` | 1,000,000 / 128,000 | chat; text, image, PDF; tools; structured output; reasoning |
| `anthropic:claude-mythos-5-1` | 1,000,000 / 128,000 | chat; text, image, PDF; tools; structured output; reasoning |
| `anthropic:claude-mythos-5-2` | 1,000,000 / 128,000 | chat; text, image, PDF; tools; structured output; reasoning |
| `anthropic:claude-opus-4-6` | 1,000,000 / 128,000 | chat; text, image, PDF; tools; structured output; reasoning |
| `anthropic:claude-opus-4-7` | 1,000,000 / 128,000 | chat; text, image, PDF; tools; structured output; reasoning |
| `anthropic:claude-opus-4-8` | 1,000,000 / 128,000 | chat; text, image, PDF; tools; structured output; reasoning |
| `anthropic:claude-opus-5` | 1,000,000 / 128,000 | chat; text, image, PDF; tools; structured output; reasoning |
| `anthropic:claude-opus-5-5` | 1,000,000 / 128,000 | chat; text, image, PDF; tools; structured output; reasoning |
| `anthropic:claude-opus-5-6` | 1,000,000 / 128,000 | chat; text, image, PDF; tools; structured output; reasoning |
| `anthropic:claude-sonnet-4-6` | 1,000,000 / 128,000 | chat; text, image, PDF; tools; structured output; reasoning |
| `anthropic:claude-sonnet-5` | 1,000,000 / 128,000 | chat; text, image, PDF; tools; structured output; reasoning |
| `anthropic:claude-sonnet-5-5` | 1,000,000 / 128,000 | chat; text, image, PDF; tools; structured output; reasoning |
| `anthropic:claude-sonnet-5-6` | 1,000,000 / 128,000 | chat; text, image, PDF; tools; structured output; reasoning |


Use Claude Sonnet 5.5 and Opus 5.5 in place of their 4.5 models.
[Anthropic retirement schedule](https://platform.claude.com/docs/en/about-claude/model-deprecations)

Undated aliases can follow newer snapshots. Restricted Mythos profiles do not
imply account entitlement; check Anthropic's
[model availability](https://platform.claude.com/docs/en/about-claude/models/choosing-a-model).
This integration targets Anthropic's API, not Bedrock or Vertex routing.
Files/managed-agent resource management is outside the wrapper.

## Further reading

The official [structured-output contract](https://platform.claude.com/docs/en/build-with-claude/structured-outputs) describes native schema constraints. [Testing](../testing.md) covers scripted behavior and replay.
