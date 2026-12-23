defmodule BeamWeaver.SubQ.ProviderTest do
  use ExUnit.Case, async: true

  alias BeamWeaver.Core.{ChatModel, DecisionModel, Message}
  alias BeamWeaver.Models
  alias BeamWeaver.Models.{ProfileRegistry, UsageCost}
  alias BeamWeaver.Stream.Events
  alias BeamWeaver.SubQ
  alias BeamWeaver.TestSupport.Conformance.Fakes.Transport

  test "registered model families resolve only for their operation" do
    for id <- ~w(subq-savant-1.4 subq-savant-latest subq-savant-1.5) do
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

  test "Savant sends its bearer key and native token cap, and keeps encrypted reasoning apart from text" do
    response = %{
      "model" => "subq-savant-1.4",
      "choices" => [%{"message" => %{"content" => "42", "reasoning" => "rt1.prd1.mZ8qT3"}, "finish_reason" => "stop"}]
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
    assert reply.response_metadata.encrypted_reasoning == "rt1.prd1.mZ8qT3"
    refute Map.has_key?(reply.response_metadata, :reasoning_content)
    assert reply.response_metadata.provider == :subq
    refute inspect(model) =~ "subq-test-secret"

    # The next turn sends the string back unchanged on its assistant message.
    assert {:ok, %{"messages" => [_first, assistant, _next]}} =
             BeamWeaver.SubQ.ChatModel.request_body(model, [Message.user("7 x 6"), reply, Message.user("and x 2?")])

    assert assistant == %{"role" => "assistant", "content" => "42", "reasoning" => "rt1.prd1.mZ8qT3"}

    assert {:ok, %{"messages" => [_, plain, _]}} =
             BeamWeaver.SubQ.ChatModel.request_body(model, [
               Message.user("a"),
               Message.assistant("b"),
               Message.user("c")
             ])

    refute Map.has_key?(plain, "reasoning")

    assert {:ok, %{"prompt_cache_key" => "conversation-1"}} =
             BeamWeaver.SubQ.ChatModel.request_body(model, [Message.user("hi")], prompt_cache_key: "conversation-1")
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

  test "Savant's encrypted reasoning is kept on the streamed reply and never shown as reasoning" do
    chunks = [
      %{"delta" => %{"reasoning" => nil}},
      %{"delta" => %{"content" => "7", "reasoning" => "rt1.prd1.mZ8qT3"}, "finish_reason" => "stop"}
    ]

    sse = Enum.map_join(chunks, fn choice -> "data: " <> BeamWeaver.JSON.encode!(%{choices: [choice]}) <> "\n\n" end)

    model =
      SubQ.chat_model(api_key: "test-key", transport: Transport, transport_opts: [body: sse <> "data: [DONE]\n\n"])

    assert {:ok, stream} = ChatModel.stream_typed_events(model, "How many?")
    events = Enum.map(stream, & &1.event)
    assert [%Events.Message{message: reply}] = Enum.filter(events, &is_struct(&1, Events.Message))
    assert reply.response_metadata.encrypted_reasoning == "rt1.prd1.mZ8qT3"
    assert Message.text(reply) == "7"
    assert for(%Events.Token{text: text} <- events, do: text) == ["7"]
    assert for(%Events.MessageChunk{chunk: %{content: [%{type: :reasoning}]}} = event <- events, do: event) == []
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

  test "Snap accepts its 2,500-choice limit and validates descriptions before dispatch" do
    model = SubQ.decision_model(api_key: "test-key", transport: Transport)
    options = Map.new(1..2_500, &{Integer.to_string(&1), nil})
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

  test "Snap prices image tokens at the image rate and can keep a request out of storage" do
    model = SubQ.decision_model(api_key: "test-key", transport: Transport)
    question = %{type: "noul", instructions: "Is the label damaged?"}
    image = %{mediaType: "image/png", base64: "iVBORw0KGgo="}
    input = %{state: "Parcel 42", questions: %{damaged: question}, images: [image]}
    answers = %{damaged: %{type: "noul", noul: 0.9}}

    usage = %{input_tokens: 512, output_tokens: 0, input_tokens_details: %{multimodal_tokens: %{image: 258}}}
    response = %{model: model.model, answers: answers, usage: usage}

    assert {:ok, reply} =
             DecisionModel.invoke(model, input, store: false, transport_opts: [parent: self(), body: response])

    assert_receive {:fake_transport_request, request}
    assert request.json["store"] == false
    assert reply.usage.input_token_details == %{image: 258}

    # The estimate uses the rates that apply on the day of the call.
    today = UsageCost.calculate(model.profile, reply.usage, at: DateTime.utc_now())
    assert_in_delta reply.metadata.cost.total_cost, today.total_cost, 1.0e-15
    assert_in_delta reply.metadata.cost.input_cost_details.image, today.input_cost_details.image, 1.0e-15

    # 254 text tokens at $0.04 and 258 image tokens at $0.08 per million.
    list = UsageCost.calculate(model.profile, reply.usage)
    assert_in_delta list.total_cost, (254 * 0.04 + 258 * 0.08) / 1_000_000, 1.0e-15

    unreported = %{model: model.model, answers: answers, usage: %{input_tokens: 512, output_tokens: 0}}
    assert {:ok, reply} = DecisionModel.invoke(model, input, transport_opts: [parent: self(), body: unreported])
    assert_receive {:fake_transport_request, request}
    refute Map.has_key?(request.json, "store")
    assert reply.metadata.cost == nil

    assert {:error, %{type: :invalid_decision_input}} = DecisionModel.invoke(model, input, store: "no")
  end

  test "Savant counts image tokens on the reply and prices them at the image rate" do
    usage = %{
      "prompt_tokens" => 290,
      "completion_tokens" => 31,
      "total_tokens" => 321,
      "prompt_tokens_details" => %{"cached_tokens" => 0, "multimodal_tokens" => %{"image" => 184}}
    }

    body = %{"model" => "subq-savant-1.5", "choices" => [%{"message" => %{"content" => "Blue."}}], "usage" => usage}
    model = SubQ.chat_model(model: "subq-savant-1.5", api_key: "test-key", transport: Transport)

    assert {:ok, reply} = ChatModel.invoke(model, "Which colour?", transport_opts: [body: body])
    assert reply.usage_metadata.input_token_details.image == 184

    cost = UsageCost.calculate(model.profile, reply.usage_metadata)
    assert_in_delta cost.input_cost, (106 * 0.10 + 184 * 0.20) / 1_000_000, 1.0e-15
    assert_in_delta cost.output_cost, 31 * 0.50 / 1_000_000, 1.0e-15
  end

  test "SubQ's prices are half off until December 27, 2026, 11:59 PM PST" do
    usage = %{input_tokens: 1_000_000, output_tokens: 1_000_000, input_token_details: %{image: 500_000}}

    for {id, list} <- [{"subq-savant-1.5", 0.65}, {"subq-savant-latest", 0.65}, {"subq-snap-1.3", 0.06}] do
      assert {:ok, profile} = ProfileRegistry.fetch(:subq, id)

      for {at, price} <- [
            {nil, list},
            {~U[2026-12-28 07:59:59Z], list / 2},
            {~U[2026-12-28 08:00:00Z], list}
          ] do
        assert_in_delta UsageCost.calculate(profile, usage, at: at).total_cost, price, 1.0e-9
      end
    end
  end
end
