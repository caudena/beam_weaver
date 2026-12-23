# SubQ

BeamWeaver uses Savant for chat, streaming, function calls and JSON Schema output. Snap answers named yes/no, choice and score questions with probabilities.

| Model | Input / output tokens | Operations and capabilities |
| --- | --- | --- |
| `subq:subq-savant-1.4` | 4,000,000 / — | chat; text, image, PDF; tools; structured output; reasoning |
| `subq:subq-savant-1.5` | 4,000,000 / — | chat; text, image, PDF; tools; structured output; reasoning |
| `subq:subq-savant-latest` | 4,000,000 / — | chat; text, image, PDF; tools; structured output; reasoning |
| `subq:subq-snap-1.3` | 393,216 / — | decision; text, image |
| `subq:subq-snap-latest` | 393,216 / — | decision; text, image |

## Credentials

In the consuming application's `config/runtime.exs`, configure the SubQ key.

```elixir
import Config
config :beam_weaver, :subq, api_key: System.fetch_env!("SUBQ_API_KEY")
```

The default API root is `https://api.subq.ai/v1`. An explicit `api_key:` or `base_url:` overrides the corresponding application setting.

## Savant chat

```elixir
alias BeamWeaver.Core.{ChatModel, Message}
model = BeamWeaver.Models.init_chat_model!("subq:subq-savant-1.4", reasoning_effort: :low)
{:ok, reply} = ChatModel.invoke(model, "What is 7 times 6? Answer with the number.")
IO.puts(Message.text(reply))
```

`subq-savant-1.5` is the next Savant version, in early access. It takes the same options and has the same prices as 1.4; `subq-savant-latest` still points to 1.4.

The adapter uses Chat Completions and sends the conversation history on each turn. The 4-million-token window is shared between input and output. Reasoning and visible text both count toward `max_tokens:`. Savant accepts `:low`, `:high` and `:max` reasoning effort and uses temperature 1. For function tools, use automatic tool selection or `tool_choice: :none`. [Chat Completions API](https://docs.subq.ai/endpoints/chat-completions-api/)

Savant returns its reasoning as an encrypted string that is not meant to be read or shown. BeamWeaver keeps it on the reply as `response_metadata.encrypted_reasoning` and sends it back unchanged with that assistant turn, so the model keeps its earlier reasoning. Keep whole replies in the history. A reply rebuilt from its text alone goes back without it. In a stream the string arrives once and belongs to the finished reply. Pass the same `prompt_cache_key:` on every turn of a conversation to make cache hits more likely.

## Snap decisions

```elixir
alias BeamWeaver.Core.DecisionModel
snap = BeamWeaver.Models.init_decision_model!("subq:subq-snap-latest")
{:ok, question} = DecisionModel.yes_no_question(snap, "Is the ticket closed?")
{:ok, probability, response} = DecisionModel.probability(snap, "The ticket is closed.", question)
IO.inspect({probability, response.model})
```

Snap accepts text or JSON state, up to 256 named questions and an optional `images` list of up to 16 entries containing `mediaType` and `base64`. A choice question takes 2 to 2,500 options. Pass `store: false` to `DecisionModel.invoke/3` to keep a request's inputs and outputs out of SubQ's storage. When Snap reports how many of the input tokens were image tokens, `response.usage.input_token_details.image` holds the count and the estimate prices them separately. Without that count a request with images has no estimate. Each request sends the model ID as supplied. The `-latest` aliases can move, and access to a versioned ID depends on the API key. [Decisions API](https://docs.subq.ai/endpoints/decisions-api/) · [Models and pricing](https://docs.subq.ai/using-the-api/models/)

Image tokens bill at twice the text rate on both models. A Savant reply reports their number in `usage_metadata.input_token_details.image`.

All token prices are half off until December 27, 2026, 11:59 PM PST. `BeamWeaver.Models.UsageCost.calculate/3` uses the list prices unless you pass the request's time as `at:`; Snap's own estimate uses the time of the call. [Models and pricing](https://docs.subq.ai/using-the-api/models/)

A 429 carries a `Retry-After` header, which the error exposes as `details.retry_after_ms` and a retry policy honors.

With `SUBQ_API_KEY` set, run the live integration tests using `mix test --only subq_live test/beam_weaver/subq/live_test.exs`.
