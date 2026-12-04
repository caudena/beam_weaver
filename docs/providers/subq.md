# SubQ

BeamWeaver uses Savant for chat, streaming, function calls and JSON Schema output. Snap answers named yes/no, choice and score questions with probabilities.

| Model | Input / output tokens | Operations and capabilities |
| --- | --- | --- |
| `subq:subq-savant-1.4` | 4,000,000 / — | chat; text, image, PDF; tools; structured output; reasoning |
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

The adapter uses Chat Completions and sends the conversation history on each turn. The 4-million-token window is shared between input and output. Reasoning and visible text both count toward `max_tokens:`. Savant accepts `:low`, `:high` and `:max` reasoning effort and uses temperature 1. For function tools, use automatic tool selection or `tool_choice: :none`. [Chat Completions API](https://docs.subq.ai/endpoints/chat-completions-api/)

## Snap decisions

```elixir
alias BeamWeaver.Core.DecisionModel
snap = BeamWeaver.Models.init_decision_model!("subq:subq-snap-latest")
{:ok, question} = DecisionModel.yes_no_question(snap, "Is the ticket closed?")
{:ok, probability, response} = DecisionModel.probability(snap, "The ticket is closed.", question)
IO.inspect({probability, response.model})
```

Snap accepts text or JSON state, named questions and an optional `images` list containing `mediaType` and `base64`. Each request sends the model ID as supplied. The `-latest` aliases can move, and access to a versioned ID depends on the API key. [Decisions API](https://docs.subq.ai/endpoints/decisions-api/) · [Models and pricing](https://docs.subq.ai/using-the-api/models/)

With `SUBQ_API_KEY` set, run the live integration tests using `mix test --only subq_live test/beam_weaver/subq/live_test.exs`.
