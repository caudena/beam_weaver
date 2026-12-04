defmodule BeamWeaver.SubQ.LiveTest do
  use ExUnit.Case, async: false
  @moduletag :subq_live
  @moduletag timeout: 120_000

  alias BeamWeaver.Core.{ChatModel, DecisionModel, Message}
  alias BeamWeaver.Models
  alias BeamWeaver.Stream.Events

  setup do
    key = System.fetch_env!("SUBQ_API_KEY")
    chat = Models.init_chat_model!("subq:subq-savant-1.4", api_key: key, reasoning_effort: :low, max_tokens: 1024)
    %{chat: chat, snap: Models.init_decision_model!("subq:subq-snap-latest", api_key: key)}
  end

  test "Savant calls a function and reads its result on the next turn", %{chat: model} do
    messages = [
      Message.system(
        "You look up shipment markers. For every lookup, first call read_marker with the shipment ID. Once the tool answers, return the marker verbatim."
      ),
      Message.user("What is the current marker for shipment SH-71?")
    ]

    tools = [
      %{
        name: "read_marker",
        description: "Look up a shipment's current marker.",
        parameters: %{
          type: "object",
          properties: %{shipment_id: %{type: "string"}},
          required: ["shipment_id"],
          additionalProperties: false
        }
      }
    ]

    assert {:ok, first} = ChatModel.invoke(model, messages, tools: tools, seed: 42, tool_choice: :auto)
    assert [%{name: "read_marker", args: %{"shipment_id" => "SH-71"}, id: id}] = first.tool_calls
    assert is_binary(id) and id != ""
    marker = "BW-" <> Base.encode16(:crypto.strong_rand_bytes(4))
    tool_result = Message.tool(marker, tool_call_id: id)
    assert {:ok, reply} = ChatModel.invoke(model, messages ++ [first, tool_result], tools: tools, tool_choice: :none)
    assert String.contains?(Message.text(reply), marker)
    assert reply.response_metadata.provider == :subq
    assert reply.usage_metadata.total_tokens > 0

    IO.inspect({reply.response_metadata.request_id, Message.text(reply), reply.usage_metadata.total_tokens},
      label: "Savant tool round trip"
    )
  end

  test "Savant returns schema-constrained JSON", %{chat: model} do
    schema = %{"type" => "object", "properties" => %{"count" => %{"type" => "integer"}}, "required" => ["count"]}

    assert {:ok, reply} =
             ChatModel.invoke(model, "The shipment contains 7 boxes. Extract the box count.",
               structured_output: {"shipment", schema}
             )

    assert reply.metadata.parsed == %{"count" => 7}
  end

  test "Savant streams a complete assistant message and usage", %{chat: model} do
    assert {:ok, stream} = ChatModel.stream_typed_events(model, "Reply with exactly STREAM_OK.")
    events = Enum.map(stream, & &1.event)
    refute Enum.any?(events, &is_struct(&1, Events.Error))
    assert %Events.Done{} = List.last(events)
    assert [%Events.Message{message: reply}] = Enum.filter(events, &is_struct(&1, Events.Message))
    assert String.trim(Message.text(reply)) == "STREAM_OK"
    assert reply.usage_metadata.total_tokens > 0

    IO.inspect({reply.response_metadata.request_id, Message.text(reply), reply.usage_metadata.total_tokens},
      label: "Savant stream"
    )
  end

  test "Snap returns the probability and token counts for a yes/no question", %{snap: model} do
    assert {:ok, q} = DecisionModel.yes_no_question(model, "Is the ticket closed?")
    assert {:ok, probability, response} = DecisionModel.probability(model, "The ticket is closed.", q)
    assert probability > 0.9 and probability <= 1
    assert response.usage.input_tokens > 0
    IO.inspect({response.request_id, response.model, probability, response.usage.total_tokens}, label: "Snap decision")
  end
end
