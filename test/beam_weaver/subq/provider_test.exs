defmodule BeamWeaver.SubQ.ProviderTest do
  use ExUnit.Case, async: true

  alias BeamWeaver.Core.{ChatModel, DecisionModel, Message}
  alias BeamWeaver.Models
  alias BeamWeaver.Stream.Events
  alias BeamWeaver.SubQ
  alias BeamWeaver.TestSupport.Conformance.Fakes.Transport

  test "registered model families resolve only for their operation" do
    for id <- ~w(subq-savant-1.4 subq-savant-latest) do
      assert {:ok, %SubQ.ChatModel{model: ^id, profile: profile}} = Models.init_chat_model("subq:" <> id)
      assert profile.provider == :subq and profile.max_context_tokens == 4_000_000
      assert {:error, %{type: :unsupported_feature}} = Models.init_decision_model("subq:" <> id)
    end

    for id <- ~w(subq-snap-1.3 subq-snap-latest) do
      assert {:ok, %SubQ.DecisionModel{model: ^id}} = Models.init_decision_model("subq:" <> id)
      assert {:error, %{type: :unsupported_feature}} = Models.init_chat_model("subq:" <> id)
    end

    assert {:error, _} = Models.init_chat_model("subq-savant-1.4")
    assert {:error, _} = Models.init_chat_model("subq:unknown-model")
    assert {:error, _} = Models.init_chat_model("subq:subq-savant-1.4", api: :responses)
    assert_raise ArgumentError, ~r/is a decision model/, fn -> SubQ.chat_model(model: "subq-snap-latest") end
    assert_raise ArgumentError, ~r/is a chat model/, fn -> SubQ.decision_model(model: "subq-savant-latest") end
  end

  test "Savant sends its bearer key and native token cap, and decodes reasoning independently of text" do
    response = %{
      "model" => "subq-savant-1.4",
      "choices" => [%{"message" => %{"content" => "42", "reasoning" => "Multiply."}, "finish_reason" => "stop"}]
    }

    model =
      SubQ.chat_model(
        api_key: "subq-test-secret",
        base_url: "https://subq.test/v1/",
        transport: Transport,
        max_tokens: 90
      )

    assert {:ok, reply} =
             ChatModel.invoke(model, "7 x 6", transport_opts: [parent: self(), body: response], max_output_tokens: 120)

    assert_receive {:fake_transport_request, request}
    assert request.url == "https://subq.test/v1/chat/completions"
    assert {"authorization", "Bearer subq-test-secret"} in request.headers
    assert request.json["max_tokens"] == 120
    refute Map.has_key?(request.json, "max_completion_tokens")
    assert Message.text(reply) == "42"
    assert reply.response_metadata.reasoning_content == "Multiply."
    assert reply.response_metadata.provider == :subq
    refute inspect(model) =~ "subq-test-secret"
  end

  test "unsupported settings and missing credentials fail before dispatch" do
    model = SubQ.chat_model(api_key: nil, transport: Transport, transport_opts: [parent: self()])

    for opts <- [[temperature: 0], [reasoning_effort: :none], [tool_choice: :required]] do
      assert {:error, %{type: :unsupported_model_param}} = ChatModel.invoke(model, "hello", opts)
    end

    assert {:error, %{type: :missing_api_key}} = ChatModel.invoke(model, "hello")
    refute_received {:fake_transport_request, _}
  end

  test "a stream ending before [DONE] fails even after a finish reason" do
    sse = ~s(data: {"choices":[{"index":0,"delta":{"content":"partial"},"finish_reason":"stop"}]}\n\n)

    for ending <- ["", ~s(data: "[DONE]"\n\n)] do
      model = SubQ.chat_model(api_key: "test-key", transport: Transport, transport_opts: [body: sse <> ending])

      assert {:error, %{type: :invalid_provider_stream}} =
               SubQ.ChatModel.stream_response(model, [Message.user("hello")])

      assert {:ok, events} = ChatModel.stream_typed_events(model, "hello")
      events = Enum.map(events, & &1.event)
      assert %Events.Error{error: %{type: :invalid_provider_stream}} = List.last(events)
      refute Enum.any?(events, &is_struct(&1, Events.Message))
    end
  end

  test "Savant reasoning deltas stay separate from the streamed answer" do
    chunks = [
      %{"delta" => %{"reasoning" => "count "}},
      %{"delta" => %{"reasoning" => "boxes"}},
      %{"delta" => %{"content" => "7", "reasoning" => nil}, "finish_reason" => "stop"}
    ]

    sse = Enum.map_join(chunks, fn choice -> "data: " <> BeamWeaver.JSON.encode!(%{choices: [choice]}) <> "\n\n" end)

    model =
      SubQ.chat_model(api_key: "test-key", transport: Transport, transport_opts: [body: sse <> "data: [DONE]\n\n"])

    assert {:ok, stream} = ChatModel.stream_typed_events(model, "How many?")
    events = Enum.map(stream, & &1.event)
    assert [%Events.Message{message: reply}] = Enum.filter(events, &is_struct(&1, Events.Message))
    assert reply.response_metadata.reasoning_content == "count boxes"
    assert Message.text(reply) == "7"
    assert for(%Events.Token{text: text} <- events, do: text) == ["7"]

    assert for(%Events.MessageChunk{chunk: %{content: [%{type: :reasoning, reasoning: text}]}} <- events, do: text) == [
             "count ",
             "boxes"
           ]
  end

  test "Snap sends the requested version and propagates the provider's access error" do
    model = Models.init_decision_model!("subq:subq-snap-1.3", api_key: "test-key", transport: Transport)
    input = %{state: "resolved", questions: %{closed: %{type: "noul", instructions: "Is the ticket closed?"}}}

    opts = [
      parent: self(),
      status: 403,
      body: %{detail: %{error_type: "permission_error", message: "Model not permitted"}}
    ]

    assert {:error, %{message: "Model not permitted", details: %{status: 403}}} =
             DecisionModel.invoke(model, input, transport_opts: opts)

    assert_receive {:fake_transport_request, request}
    assert request.url == "https://api.subq.ai/v1/systemone"
    assert request.json["model"] == "subq-snap-1.3"
    refute_received {:fake_transport_request, _}
  end

  test "Snap accepts its 10,000-choice limit and validates descriptions before dispatch" do
    model = SubQ.decision_model(api_key: "test-key", transport: Transport)
    options = Map.new(1..10_000, &{Integer.to_string(&1), nil})
    assert {:ok, q} = DecisionModel.choice_question(model, "Which option?", options)
    assert {:error, _} = DecisionModel.choice_question(model, "Which option?", Map.put(options, "extra", nil))

    input = %{state: "Use 1", questions: %{q: q}}

    answer = %{
      type: "choice",
      choice: "1",
      confidence: 1.0,
      probabilities: Map.new(options, fn {id, _} -> {id, if(id == "1", do: 1, else: 0)} end)
    }

    response = %{model: model.model, answers: %{q: answer}, usage: %{input_tokens: 300, output_tokens: 0}}
    assert {:ok, reply} = DecisionModel.invoke(model, input, transport_opts: [body: response])
    assert reply.answers["q"].choice == "1"

    for invalid <- [
          %{type: "choice", criteria: %{"a" => 5, "b" => nil}},
          %{type: "score", criteria: ["first", nil]},
          %{type: "box"}
        ] do
      input = %{state: "", questions: %{q: Map.put(invalid, :instructions, "Evaluate.")}}

      assert {:error, %{type: :invalid_decision_input}} =
               DecisionModel.invoke(model, input, transport_opts: [parent: self()])
    end

    refute_received {:fake_transport_request, _}
  end

  test "Snap preserves the provider message and request ID on a plain-text detail error" do
    model = SubQ.decision_model(api_key: "test-key", transport: Transport)
    {:ok, question} = DecisionModel.yes_no_question(model, "Is it open?")
    opts = [status: 422, body: %{detail: "invalid image"}, headers: [{"x-request-id", "req-422"}]]

    assert {:error, %{message: "invalid image", details: %{status: 422, request_id: "req-422"}}} =
             DecisionModel.probability(model, "", question, transport_opts: opts)
  end
end
