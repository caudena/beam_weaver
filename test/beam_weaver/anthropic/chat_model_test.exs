defmodule BeamWeaver.Anthropic.ChatModelTest do
  use ExUnit.Case, async: true

  alias BeamWeaver.Agent.StructuredOutput
  alias BeamWeaver.Anthropic.ChatModel
  alias BeamWeaver.Anthropic.Client
  alias BeamWeaver.Core.Error
  alias BeamWeaver.Anthropic.Messages
  alias BeamWeaver.Anthropic.Tools
  alias BeamWeaver.Core.ChatModel, as: CoreChatModel
  alias BeamWeaver.Core.Message
  alias BeamWeaver.Core.Tool
  alias BeamWeaver.Core.Messages.ToolCall
  alias BeamWeaver.Models

  test "constructor accepts explicit options and streaming intent" do
    model =
      ChatModel.new(
        model: "fixture-model",
        profile: %{max_output_tokens: 123},
        endpoint: "https://proxy.test/v1/messages",
        count_tokens_endpoint: "https://proxy.test/v1/messages/count_tokens"
      )

    assert model.model == "fixture-model"
    assert model.endpoint == "https://proxy.test/v1/messages"
    assert model.count_tokens_endpoint == "https://proxy.test/v1/messages/count_tokens"
    assert model.max_tokens == 123

    assert ChatModel.should_stream?(%ChatModel{streaming: true})
    assert ChatModel.should_stream?(%ChatModel{}, stream: true)
    refute ChatModel.should_stream?(%ChatModel{})
  end

  test "namespace constructor preserves explicit endpoints" do
    model =
      BeamWeaver.Anthropic.chat_model(
        endpoint: "https://proxy.test/v1/messages",
        count_tokens_endpoint: "https://proxy.test/v1/messages/count_tokens"
      )

    assert model.endpoint == "https://proxy.test/v1/messages"
    assert model.count_tokens_endpoint == "https://proxy.test/v1/messages/count_tokens"
  end

  test "client constructor reads config defaults and builds Anthropic headers" do
    BeamWeaver.TestSupport.ConfigHelper.put_config(:anthropic, api_key: "env-secret")

    client =
      Client.new(
        betas: ["tools-beta"],
        default_headers: [{"user-agent", "beam-weaver-test"}]
      )

    request = Client.request(client, %{"model" => "claude-haiku-4-5-20251001"})

    assert request.url == "https://api.anthropic.com/v1/messages"
    assert {"x-api-key", "env-secret"} in request.headers
    assert {"anthropic-version", "2023-06-01"} in request.headers
    assert {"anthropic-beta", "tools-beta"} in request.headers
    assert {"user-agent", "beam-weaver-test"} in request.headers
  end

  test "invokes Anthropic Messages API through fake transport and decodes assistant text" do
    model =
      ChatModel.new(
        model: "claude-haiku-4-5-20251001",
        api_key: "anthropic-secret",
        transport: BeamWeaver.TestSupport.Conformance.Fakes.Transport,
        transport_opts: [
          parent: self(),
          expect: %{
            method: :post,
            path: "/v1/messages",
            json: %{
              "model" => "claude-haiku-4-5-20251001",
              "max_tokens" => 64_000,
              "messages" => [%{"role" => "user", "content" => "ping"}],
              "stream" => false
            }
          },
          body: %{
            "id" => "msg_fake",
            "type" => "message",
            "role" => "assistant",
            "model" => "claude-haiku-4-5-20251001",
            "content" => [%{"type" => "text", "text" => "pong"}],
            "usage" => %{"input_tokens" => 1, "output_tokens" => 1}
          }
        ]
      )

    assert {:ok, %Message{} = response} = CoreChatModel.invoke(model, [Message.user("ping")])
    assert Message.text(response) == "pong"
    assert response.usage_metadata == %{input_tokens: 1, output_tokens: 1, total_tokens: 2}

    assert_received {:fake_transport_request, request}
    assert {"x-api-key", "anthropic-secret"} in request.headers
    assert {"anthropic-version", "2023-06-01"} in request.headers
  end

  test "Claude Sonnet 5 responses preserve headers, usage, thinking, and model metadata" do
    model =
      ChatModel.new(
        model: "claude-sonnet-5",
        api_key: "anthropic-secret",
        transport: BeamWeaver.TestSupport.Conformance.Fakes.Transport,
        transport_opts: [
          parent: self(),
          expect: %{
            method: :post,
            path: "/v1/messages",
            json: %{
              "model" => "claude-sonnet-5",
              "max_tokens" => 128_000,
              "messages" => [%{"role" => "user", "content" => "ping"}],
              "stream" => false,
              "thinking" => %{"type" => "adaptive"},
              "output_config" => %{"effort" => "xhigh"}
            }
          },
          headers: [
            {"content-type", "application/json"},
            {"request-id", "req-sonnet-5"},
            {"anthropic-ratelimit-requests-remaining", "99"},
            {"anthropic-organization-id", "org_123"}
          ],
          body: %{
            "id" => "msg_sonnet_5",
            "type" => "message",
            "role" => "assistant",
            "model" => "claude-sonnet-5",
            "content" => [%{"type" => "text", "text" => "OK"}],
            "stop_reason" => "end_turn",
            "stop_details" => nil,
            "usage" => %{
              "input_tokens" => 2,
              "cache_read_input_tokens" => 3,
              "cache_creation_input_tokens" => 5,
              "cache_creation" => %{
                "ephemeral_5m_input_tokens" => 1,
                "ephemeral_1h_input_tokens" => 4
              },
              "output_tokens" => 8,
              "output_tokens_details" => %{"thinking_tokens" => 7},
              "service_tier" => "standard",
              "inference_geo" => "global"
            }
          }
        ]
      )

    assert {:ok, %Message{} = response} =
             CoreChatModel.invoke(model, [Message.user("ping")],
               thinking: %{type: :adaptive},
               effort: :xhigh
             )

    assert Message.text(response) == "OK"
    assert response.response_metadata.model.model == "claude-sonnet-5"
    assert response.response_metadata.model.requested_model == "claude-sonnet-5"
    assert response.response_metadata.reasoning.requested_effort == :xhigh
    assert response.response_metadata.transport.request_id == "req-sonnet-5"
    assert response.response_metadata.request_id == "req-sonnet-5"

    assert response.response_metadata.headers == %{
             request_id: "req-sonnet-5",
             anthropic_ratelimit_requests_remaining: "99",
             anthropic_organization_id: "org_123"
           }

    refute Map.has_key?(response.response_metadata.transport, :headers)
    assert response.response_metadata.provider_metadata.raw.raw_provider_response["model"] == "claude-sonnet-5"
    assert response.response_metadata.provider_metadata.raw.raw_provider_response["usage"]["service_tier"] == "standard"
    assert response.response_metadata.usage.reasoning_tokens == 7
    assert response.response_metadata.usage.output_token_details.thinking_tokens == 7
    assert response.response_metadata.usage.service_tier == "standard"
    assert response.response_metadata.usage.inference_geo == "global"
    assert response.response_metadata.usage.cache_creation_tokens == 5
    assert response.usage_metadata.input_token_details.cache_creation == 5
    assert response.usage_metadata.output_token_details.thinking_tokens == 7

    assert_received {:fake_transport_request, request}
    assert {"anthropic-version", "2023-06-01"} in request.headers
  end

  test "request body includes tools, structured output, thinking, mcp betas, and reused container" do
    model =
      ChatModel.new(
        model: "claude-sonnet-4-6",
        thinking: %{type: :enabled, budget_tokens: 1024},
        reuse_last_container: true
      )

    previous =
      Message.assistant("done",
        response_metadata: %{container: %{"id" => "container_123"}}
      )

    assert {:ok, body} =
             ChatModel.request_body(
               model,
               [Message.user("run"), previous, Message.user("again")],
               tools: [Tools.web_fetch()],
               response_format: %{schema: %{type: :object, properties: %{ok: %{type: :boolean}}}},
               mcp_servers: [%{type: :url, url: "https://mcp.example.test/mcp", name: "mcp"}],
               cache_control: %{type: :ephemeral},
               metadata: %{user_id: "user_123"},
               service_tier: :auto,
               diagnostics: %{trace: true},
               speed: :standard,
               user_profile_id: "profile_123",
               effort: :medium,
               parallel_tool_calls: false,
               tool_choice: :auto,
               stream: true
             )

    assert body["thinking"] == %{"type" => "enabled", "budget_tokens" => 1024}
    assert body["container"] == "container_123"
    assert body["cache_control"] == %{"type" => "ephemeral"}
    assert body["metadata"] == %{"user_id" => "user_123"}
    assert body["service_tier"] == "auto"
    assert body["diagnostics"] == %{"trace" => true}
    assert body["speed"] == "standard"
    refute Map.has_key?(body, "user_profile_id")
    assert body["tools"] == [%{"type" => "web_fetch_20260318", "name" => "web_fetch"}]
    assert body["tool_choice"] == %{"type" => "auto", "disable_parallel_tool_use" => true}
    assert body["output_config"]["effort"] == "medium"
    assert body["output_config"]["format"]["type"] == "json_schema"
    assert "mcp-client-2025-11-20" in body["betas"]
    assert "user-profiles-2026-08-18" in body["betas"]
  end

  test "user profile attribution and inferred betas are sent as headers, not body fields" do
    model =
      ChatModel.new(
        model: "claude-sonnet-4-6",
        api_key: "anthropic-secret",
        transport: BeamWeaver.TestSupport.Conformance.Fakes.Transport,
        transport_opts: [
          parent: self(),
          body: %{
            "id" => "msg_fake",
            "type" => "message",
            "role" => "assistant",
            "model" => "claude-sonnet-4-6",
            "content" => [%{"type" => "text", "text" => "ok"}],
            "usage" => %{"input_tokens" => 1, "output_tokens" => 1}
          }
        ]
      )

    assert {:ok, %Message{}} =
             CoreChatModel.invoke(model, [Message.user("go")], user_profile_id: "profile_123")

    assert_received {:fake_transport_request, request}

    assert {"anthropic-user-profile-id", "profile_123"} in request.headers

    assert Enum.any?(request.headers, fn
             {"anthropic-beta", value} ->
               String.contains?(value, "user-profiles-2026-08-18")

             _ ->
               false
           end)

    refute Map.has_key?(request.json, "betas")
    refute Map.has_key?(request.json, "user_profile_id")
  end

  test "workspace selection is sent as an Anthropic header for both Messages endpoints" do
    model = ChatModel.new(model: "claude-opus-5-5", workspace_id: "wrkspc_default")

    assert {:ok, body} = ChatModel.request_body(model, [Message.user("hello")])
    refute Map.has_key?(body, "workspace_id")

    client = Client.new(workspace_id: "wrkspc_default")
    message_request = Client.request(client, body)

    count_request =
      Client.request(client, %{"model" => model.model, "messages" => []},
        endpoint: client.count_tokens_endpoint,
        workspace_id: "wrkspc_override"
      )

    assert {"anthropic-workspace-id", "wrkspc_default"} in message_request.headers
    assert {"anthropic-workspace-id", "wrkspc_override"} in count_request.headers
    refute Map.has_key?(message_request.json, "workspace_id")
    refute Map.has_key?(count_request.json, "workspace_id")

    response_client =
      Client.new(
        api_key: "test-key",
        transport: BeamWeaver.TestSupport.Conformance.Fakes.Transport,
        transport_opts: [
          headers: [{"anthropic-workspace-id", "wrkspc_response"}],
          body: %{"id" => "msg_workspace", "content" => []}
        ]
      )

    assert {:ok, response} = Client.messages(response_client, body)

    assert get_in(response, ["_beamweaver_response_header_metadata", :headers, :anthropic_workspace_id]) ==
             "wrkspc_response"
  end

  test "explicit container and count-token-only options match Anthropic schema" do
    model = ChatModel.new(model: "claude-sonnet-4-6")

    previous =
      Message.assistant("done",
        response_metadata: %{container: %{"id" => "container_old"}}
      )

    assert {:ok, body} =
             ChatModel.request_body(
               model,
               [Message.user("start"), previous, Message.user("again")],
               container: "container_explicit",
               reuse_last_container: true
             )

    assert body["container"] == "container_explicit"

    assert {:ok, count_body} =
             BeamWeaver.Anthropic.ChatModel.RequestBuilder.count_tokens_body(
               model,
               [Message.user("count")],
               cache_control: %{type: :ephemeral},
               thinking: %{type: :enabled, budget_tokens: 1024},
               tool_choice: :auto,
               output_config: %{effort: :low},
               mcp_servers: [%{type: :url, url: "https://mcp.example.test/mcp", name: "mcp"}],
               speed: :standard
             )

    assert count_body["cache_control"] == %{"type" => "ephemeral"}
    assert count_body["thinking"] == %{"type" => "enabled", "budget_tokens" => 1024}
    assert count_body["tool_choice"] == %{"type" => "auto"}
    assert count_body["output_config"] == %{"effort" => "low"}

    assert count_body["mcp_servers"] == [
             %{"type" => "url", "url" => "https://mcp.example.test/mcp", "name" => "mcp"}
           ]

    assert count_body["speed"] == "standard"
    assert "mcp-client-2025-11-20" in count_body["betas"]
  end

  test "Claude Opus 4.8 rejects deprecated sampling controls before transport" do
    model = ChatModel.new(model: "claude-opus-4-8")

    assert {:error, error} =
             ChatModel.request_body(model, [Message.user("hello")],
               temperature: 0.5,
               top_k: 5,
               top_p: 0.9
             )

    assert error.type == :unsupported_model_param
    assert error.details.provider == :anthropic
    assert error.details.model == "claude-opus-4-8"
    assert Enum.sort(error.details.params) == [:temperature, :top_k, :top_p]

    # Claude 4.7 and later take each control only at its default, and never both.
    assert {:ok, %{"temperature" => 1.0} = body} =
             ChatModel.request_body(model, [Message.user("hello")], temperature: 1.0)

    refute Map.has_key?(body, "top_k")

    assert {:ok, %{"top_p" => 0.99}} = ChatModel.request_body(model, [Message.user("hello")], top_p: 0.99)

    for sampling <- [[temperature: 1.0, top_p: 0.99], [top_p: 1]] do
      assert {:error, error} = ChatModel.request_body(model, [Message.user("hello")], sampling)
      assert error.type == :unsupported_model_param
      assert Enum.sort(error.details.params) == Enum.sort(Keyword.keys(sampling))
    end
  end

  test "Claude Opus 4.8 requires adaptive thinking when thinking is enabled" do
    model = ChatModel.new(model: "claude-opus-4-8")

    assert {:error, error} =
             ChatModel.request_body(model, [Message.user("hello")], thinking: %{type: :enabled, budget_tokens: 1024})

    assert error.type == :unsupported_model_param
    assert error.details.params == [:thinking]
    assert error.details.reason =~ "adaptive thinking"

    assert {:error, count_error} =
             BeamWeaver.Anthropic.ChatModel.RequestBuilder.count_tokens_body(
               model,
               [Message.user("hello")],
               thinking: %{type: :enabled, budget_tokens: 1024}
             )

    assert count_error.details.params == [:thinking]

    assert {:ok, body} =
             ChatModel.request_body(model, [Message.user("hello")],
               thinking: %{type: :adaptive},
               effort: :high
             )

    assert body["thinking"] == %{"type" => "adaptive"}
    assert body["output_config"] == %{"effort" => "high"}
  end

  describe "reasoning_effort" do
    defp effort_body(model_opts, call_opts) do
      model = ChatModel.new(model_opts)

      with {:ok, body} <- ChatModel.request_body(model, [Message.user("hello")], call_opts),
           do: {:ok, Map.take(body, ["output_config", "thinking"])}
    end

    # `reasoning_effort` is the standard name of Anthropic's `effort`, and
    # turns on adaptive thinking, with its summary shown, on a model that
    # takes only adaptive thinking.
    test "is sent as output_config.effort" do
      assert {:ok, %{"output_config" => %{"effort" => "low"}, "thinking" => thinking}} =
               effort_body([model: "claude-opus-4-7", reasoning_effort: :low], [])

      assert thinking == %{"type" => "adaptive", "display" => "summarized"}

      assert {:ok, %{"output_config" => %{"effort" => "medium"}}} =
               effort_body([model: "claude-opus-4-7"], reasoning_effort: :medium)
    end

    test "effort: wins over reasoning_effort:, and the call's over the model's" do
      assert {:ok, %{"output_config" => %{"effort" => "high"}}} =
               effort_body([model: "claude-opus-4-7", reasoning_effort: :low, effort: :high], [])

      assert {:ok, %{"output_config" => %{"effort" => "medium"}}} =
               effort_body([model: "claude-opus-4-7", effort: :high], reasoning_effort: :medium)

      assert {:ok, %{"output_config" => %{"effort" => "low"}}} =
               effort_body([model: "claude-opus-4-7", effort: :high], output_config: %{effort: :low})
    end

    test "keeps the thinking the request sets, and adds none on a model with a thinking budget" do
      assert {:ok, %{"thinking" => %{"type" => "disabled"}}} =
               effort_body([model: "claude-opus-4-7", reasoning_effort: :low], thinking: %{type: :disabled})

      assert {:ok, body} = effort_body([model: "claude-sonnet-4-6", reasoning_effort: :max], [])
      assert body == %{"output_config" => %{"effort" => "max"}}
    end

    test "an effort the model doesn't take is an error before the request" do
      assert {:error, %Error{type: :unsupported_model_param, details: details}} =
               effort_body([model: "claude-opus-4-6"], reasoning_effort: :xhigh)

      assert details.params == [:reasoning_effort]
      assert details.supported == [:low, :medium, :high, :max]

      assert {:error, %Error{details: %{params: [:reasoning_effort]}}} =
               effort_body([model: "claude-haiku-4-5"], reasoning_effort: :low)
    end
  end

  test "Claude Opus 5 defaults to adaptive thinking and enforces its effort cap" do
    model = ChatModel.new(model: "claude-opus-5")

    assert {:ok, body} =
             ChatModel.request_body(model, [Message.user("hello")], effort: :max)

    assert body["thinking"] == %{"type" => "adaptive", "display" => "summarized"}
    assert body["output_config"] == %{"effort" => "max"}

    for effort <- [:xhigh, :max] do
      assert {:error, error} =
               ChatModel.request_body(model, [Message.user("hello")],
                 thinking: %{type: :disabled},
                 effort: effort
               )

      assert error.type == :unsupported_model_param
      assert error.details.model == "claude-opus-5"
      assert error.details.params == [:thinking, :effort]
      assert error.details.reason =~ "high effort or below"
    end

    assert {:error, nested_error} =
             ChatModel.request_body(model, [Message.user("hello")],
               thinking: %{type: :disabled},
               output_config: %{effort: :max}
             )

    assert nested_error.details.params == [:thinking, :effort]

    assert {:ok, disabled_body} =
             ChatModel.request_body(model, [Message.user("hello")],
               thinking: %{type: :disabled},
               effort: :high
             )

    assert disabled_body["thinking"] == %{"type" => "disabled"}
    assert disabled_body["output_config"] == %{"effort" => "high"}
  end

  test "Claude Opus 5 supports fallback and mid-conversation instruction surfaces" do
    model = ChatModel.new(model: "claude-opus-5")

    messages = [
      Message.system("Review code carefully."),
      Message.user("Review module A."),
      Message.assistant("Module A looks good."),
      Message.user("Now review module B."),
      Message.system(
        [
          %{type: :text, text: "Use the new security checklist."},
          %{type: :tool_addition, name: "security_scan"}
        ],
        metadata: %{clear_at: :next_user_message, output_config: %{effort: :max}}
      )
    ]

    assert {:ok, body} =
             ChatModel.request_body(model, messages, fallbacks: :default)

    assert body["system"] == "Review code carefully."
    assert List.last(body["messages"])["role"] == "system"
    assert List.last(body["messages"])["clear_at"] == "next_user_message"
    assert List.last(body["messages"])["output_config"] == %{"effort" => "max"}

    assert List.last(body["messages"])["content"] |> List.last() == %{
             "type" => "tool_addition",
             "tool" => %{
               "type" => "tool_reference",
               "name" => "security_scan"
             }
           }

    assert body["fallbacks"] == "default"
    assert "mid-conversation-tool-changes-2026-07-01" in body["betas"]
    assert "mid-conversation-system-clear-at-2026-08-21" in body["betas"]
    assert "mid-conversation-output-config-2026-07-01" in body["betas"]
    assert "server-side-fallback-2026-07-01" in body["betas"]

    assert {:ok, explicit_fallback_body} =
             ChatModel.request_body(model, [Message.user("hello")],
               fallbacks: [%{model: "claude-opus-4-8", max_tokens: 8_192}]
             )

    assert explicit_fallback_body["fallbacks"] == [
             %{"model" => "claude-opus-4-8", "max_tokens" => 8_192}
           ]

    assert "server-side-fallback-2026-06-01" in explicit_fallback_body["betas"]
  end

  test "fallback credit supports strict and best-effort retries without conflicting fallbacks" do
    model = ChatModel.new(model: "claude-fable-5-1")
    messages = [Message.user("Complete this"), Message.assistant("Partial answer")]

    assert {:ok, string_body} =
             ChatModel.request_body(model, messages, fallback_credit_token: "credit-token")

    assert string_body["fallback_credit_token"] == "credit-token"
    assert "fallback-credit-2026-07-01" in string_body["betas"]

    assert {:ok, object_body} =
             ChatModel.request_body(model, messages,
               fallback_credit_token: %{token: "credit-token", mode: :best_effort}
             )

    assert object_body["fallback_credit_token"] == %{
             "token" => "credit-token",
             "mode" => "best_effort"
           }

    assert {:error, conflict} =
             ChatModel.request_body(model, [Message.user("Retry")],
               fallback_credit_token: "credit-token",
               fallbacks: :default
             )

    assert conflict.details.params == [:fallback_credit_token, :fallbacks]

    assert {:error, invalid_object} =
             ChatModel.request_body(model, [Message.user("Retry")], fallback_credit_token: %{mode: :best_effort})

    assert invalid_object.details.params == [:fallback_credit_token]

    assert {:error, incompatible_prefill} =
             ChatModel.request_body(model, messages,
               fallback_credit_token: "credit-token",
               response_format: %{schema: %{type: :object}}
             )

    assert incompatible_prefill.type == :invalid_message
  end

  test "Claude Opus 5 rejects unsupported sampling controls and takes web fetch" do
    model = ChatModel.new(model: "claude-opus-5")

    assert {:error, sampling_error} =
             ChatModel.request_body(model, [Message.user("hello")], temperature: 0.5)

    assert sampling_error.type == :unsupported_model_param
    assert sampling_error.details.params == [:temperature]

    assert {:ok, %{"tools" => [%{"type" => "web_fetch_20260318"}]}} =
             ChatModel.request_body(model, [Message.user("hello")], tools: [Tools.web_fetch()])
  end

  test "fast mode adds the research preview header on Claude Opus 5 only" do
    messages = [Message.user("hello")]

    assert {:ok, %{"speed" => "fast", "betas" => ["fast-mode-2026-02-01"]}} =
             ChatModel.request_body(ChatModel.new(model: "claude-opus-5"), messages, speed: :fast)

    assert {:ok, body} = ChatModel.request_body(ChatModel.new(model: "claude-opus-5-5"), messages, speed: :fast)
    assert body["speed"] == "fast"
    refute Map.has_key?(body, "betas")

    for id <- ["claude-opus-4-8", "claude-opus-4-7", "claude-opus-4-6"] do
      {:ok, profile} = BeamWeaver.Models.ProfileRegistry.fetch(:anthropic, id)
      refute Map.has_key?(profile.extra, :fast_mode_price_multiplier)
    end
  end

  test "Claude Sonnet 5 uses adaptive thinking effort and rejects deprecated controls" do
    model = ChatModel.new(model: "claude-sonnet-5")

    assert {:error, sampling_error} =
             ChatModel.request_body(model, [Message.user("hello")],
               temperature: 0.5,
               top_k: 5,
               top_p: 0.9
             )

    assert sampling_error.type == :unsupported_model_param
    assert sampling_error.details.model == "claude-sonnet-5"
    assert Enum.sort(sampling_error.details.params) == [:temperature, :top_k, :top_p]

    assert {:error, thinking_error} =
             ChatModel.request_body(model, [Message.user("hello")], thinking: %{type: :enabled, budget_tokens: 1024})

    assert thinking_error.type == :unsupported_model_param
    assert thinking_error.details.params == [:thinking]
    assert thinking_error.details.reason =~ "adaptive thinking"

    assert {:ok, body} =
             ChatModel.request_body(model, [Message.user("hello")],
               thinking: %{type: :adaptive},
               effort: :max
             )

    assert body["thinking"] == %{"type" => "adaptive"}
    assert body["output_config"] == %{"effort" => "max"}
  end

  test "adaptive-only models reject disabled thinking, forced tools and legacy computer tools" do
    model = ChatModel.new(model: "claude-opus-5-5")
    messages = [Message.user("hello")]

    for builder <- [
          &ChatModel.request_body/3,
          &BeamWeaver.Anthropic.ChatModel.RequestBuilder.count_tokens_body/3
        ] do
      assert {:error, thinking_error} = builder.(model, messages, thinking: %{type: :disabled})
      assert thinking_error.details.params == [:thinking]

      assert {:error, tool_error} = builder.(model, messages, tool_choice: :any)
      assert tool_error.details.supported == [:auto, :none]

      for tool <- [Tools.computer(), Tools.computer(type: "computer_20251124")] do
        assert {:error, computer_error} = builder.(model, messages, tools: [tool])
        assert computer_error.type == :unsupported_feature
        assert computer_error.details.unsupported_server_tools == [:legacy_computer]
      end

      assert {:ok, body} =
               builder.(model, messages,
                 thinking: %{type: :adaptive},
                 effort: :max,
                 tools: [Tools.computer_toolset()]
               )

      assert body["model"] == "claude-opus-5-5"
      assert body["output_config"]["effort"] == "max"
    end
  end

  test "Anthropic on-demand compaction sends the beta and replays its signed block" do
    model = ChatModel.new(model: "claude-opus-5-5")
    history = [Message.user("Plan the work"), Message.assistant("First draft")]

    assert {:ok, request} =
             ChatModel.request_body(model, history, compaction: %{type: :summarize, instructions: "Keep decisions."})

    assert request["compaction"] == %{
             "type" => "summarize",
             "instructions" => "Keep decisions."
           }

    assert "compact-2026-09-04" in request["betas"]

    assert {:ok, count_request} =
             BeamWeaver.Anthropic.ChatModel.RequestBuilder.count_tokens_body(
               model,
               history,
               compaction: %{type: :summarize}
             )

    assert count_request["compaction"] == %{"type" => "summarize"}
    assert "compact-2026-09-04" in count_request["betas"]

    assert {:error, conflict} =
             ChatModel.request_body(model, history,
               compaction: %{type: :summarize},
               context_management: %{edits: []}
             )

    assert conflict.details.params == [:compaction, :context_management]

    assert {:error, pending_tool_error} =
             ChatModel.request_body(
               model,
               [
                 Message.user("Find it"),
                 Message.assistant("", tool_calls: [%ToolCall{id: "toolu_1", name: "lookup", args: %{}}])
               ],
               compaction: %{type: :summarize}
             )

    assert pending_tool_error.details.requirement == :completed_tool_results

    block = %{
      "type" => "compaction",
      "content" => "Summary of decisions",
      "signature" => "signed-summary",
      "tool_changes" => []
    }

    response = %{
      "id" => "msg_summary",
      "model" => "claude-opus-5-5",
      "role" => "assistant",
      "content" => [block],
      "stop_reason" => "compaction",
      "usage" => %{
        "input_tokens" => 0,
        "output_tokens" => 0,
        "iterations" => [
          %{
            "type" => "compaction",
            "input_tokens" => 100,
            "cache_read_input_tokens" => 20,
            "cache_creation_input_tokens" => 5,
            "cache_creation" => %{"ephemeral_5m_input_tokens" => 5},
            "output_tokens" => 50
          }
        ]
      }
    }

    assert {:ok, summary} = Messages.response_to_message(response)

    assert summary.usage_metadata.input_tokens == 125
    assert summary.usage_metadata.output_tokens == 50
    assert summary.usage_metadata.input_token_details.cache_read == 20

    assert {:ok, next_request} =
             ChatModel.request_body(model, [summary, Message.user("Continue")])

    assert get_in(next_request, ["messages", Access.at(0), "content", Access.at(0)]) == block
    assert "compact-2026-09-04" in next_request["betas"]

    transport_model =
      ChatModel.new(
        model: "claude-opus-5-5",
        api_key: "test-key",
        transport: BeamWeaver.TestSupport.Conformance.Fakes.Transport,
        transport_opts: [parent: self(), body: response]
      )

    assert {:ok, %Message{}} =
             CoreChatModel.invoke(transport_model, history, compaction: %{type: :summarize})

    assert_received {:fake_transport_request, transport_request}
    assert transport_request.json["compaction"] == %{"type" => "summarize"}

    assert Enum.any?(transport_request.headers, fn
             {"anthropic-beta", value} -> String.contains?(value, "compact-2026-09-04")
             _header -> false
           end)
  end

  test "inline tool definitions and MCP listings infer the current beta headers" do
    model = ChatModel.new(model: "claude-opus-5-5")

    inline_tool = %{
      type: :tool_addition,
      tool: %{
        type: :tool_definition,
        definition: %{name: "lookup", input_schema: %{"type" => "object"}}
      }
    }

    assert {:ok, request} =
             ChatModel.request_body(model, [Message.user("Find it"), Message.system([inline_tool])])

    assert get_in(request, ["messages", Access.at(1), "content", Access.at(0), "tool", "type"]) ==
             "tool_definition"

    assert "inline-tools-2026-09-15" in request["betas"]
    refute "mid-conversation-tool-changes-2026-07-01" in request["betas"]

    listing = %{
      "type" => "mcp_tool_listing",
      "mcp_server_name" => "docs",
      "tools" => [%{"name" => "search", "input_schema" => %{"type" => "object"}}]
    }

    assert {:ok, listing_message} =
             Messages.response_to_message(%{
               "id" => "msg_listing",
               "model" => "claude-opus-5-5",
               "content" => [listing]
             })

    assert {:ok, replay} =
             ChatModel.request_body(model, [listing_message, Message.user("Use the same tools")])

    assert get_in(replay, ["messages", Access.at(0), "content", Access.at(0)]) == listing
    assert "mcp-client-2026-09-15" in replay["betas"]

    pinned_toolset =
      Tools.mcp_toolset(
        mcp_server_name: "docs",
        tools: [%{name: "search", input_schema: %{"type" => "object"}}]
      )

    assert {:ok, pinned_request} =
             ChatModel.request_body(model, [Message.user("Search docs")], tools: [pinned_toolset])

    assert get_in(pinned_request, ["tools", Access.at(0), "tools", Access.at(0), "name"]) == "search"
    assert "mcp-client-2026-09-15" in pinned_request["betas"]
    refute "mcp-client-2025-11-20" in pinned_request["betas"]
  end

  test "web fetch URL source filters are preserved in Anthropic tool declarations" do
    model = ChatModel.new(model: "claude-opus-5-5")

    assert {:ok, body} =
             ChatModel.request_body(model, [Message.user("Fetch the cited page")],
               tools: [
                 Tools.web_fetch(
                   url_sources: %{
                     user_input: %{type: :none},
                     server_tool_results: %{type: :all}
                   }
                 )
               ]
             )

    assert get_in(body, ["tools", Access.at(0), "url_sources"]) == %{
             "user_input" => %{"type" => "none"},
             "server_tool_results" => %{"type" => "all"}
           }
  end

  test "Claude Fable 5.1 and Mythos 5.1 require adaptive thinking and reject forced tools" do
    messages = [Message.user("hello")]

    for model_id <- ["claude-fable-5-1", "claude-mythos-5-1"] do
      model = ChatModel.new(model: model_id)

      assert {:error, thinking_error} =
               ChatModel.request_body(model, messages, thinking: %{type: :disabled})

      assert thinking_error.type == :unsupported_model_param
      assert thinking_error.details.model == model_id
      assert thinking_error.details.params == [:thinking]
      assert thinking_error.details.reason =~ "always on"

      assert {:error, count_thinking_error} =
               BeamWeaver.Anthropic.ChatModel.RequestBuilder.count_tokens_body(
                 model,
                 messages,
                 thinking: %{type: :disabled}
               )

      assert count_thinking_error.details.params == [:thinking]

      for choice <- [:any, :lookup, %{type: :tool, name: "lookup"}] do
        assert {:error, tool_choice_error} =
                 ChatModel.request_body(model, messages, tool_choice: choice)

        assert tool_choice_error.type == :unsupported_model_param
        assert tool_choice_error.details.model == model_id
        assert tool_choice_error.details.params == [:tool_choice]
        assert tool_choice_error.details.supported == [:auto, :none]

        assert {:error, count_tool_choice_error} =
                 BeamWeaver.Anthropic.ChatModel.RequestBuilder.count_tokens_body(
                   model,
                   messages,
                   tool_choice: choice
                 )

        assert count_tool_choice_error.details.params == [:tool_choice]
      end

      for choice <- [:auto, :none] do
        assert {:ok, body} =
                 ChatModel.request_body(model, messages,
                   thinking: %{type: :adaptive},
                   effort: :max,
                   tool_choice: choice
                 )

        assert body["thinking"] == %{"type" => "adaptive"}
        assert body["output_config"] == %{"effort" => "max"}
        assert body["tool_choice"] == %{"type" => Atom.to_string(choice)}
      end
    end
  end

  test "the October API version rejects sampling and incompatible message blocks locally" do
    legacy = ChatModel.new(model: "claude-sonnet-4-6", temperature: 0.2)
    messages = [Message.user("hello")]

    assert {:ok, %{"temperature" => 0.2}} = ChatModel.request_body(legacy, messages)

    assert {:error, %{details: %{params: [:temperature]}}} =
             ChatModel.request_body(legacy, messages, anthropic_version: "2026-10-21")

    current = ChatModel.new(model: "claude-sonnet-4-6", anthropic_version: "2026-10-21")
    doc = BeamWeaver.Core.ContentBlock.file(url: "https://example.test/doc.pdf", mime_type: "application/pdf")

    assert {:error, %{type: :invalid_messages, message: reason}} =
             ChatModel.request_body(current, [Message.user("hello"), Message.assistant([doc])])

    assert reason =~ "direct document blocks"

    cited =
      BeamWeaver.Core.ContentBlock.unknown("text", %{
        "type" => "text",
        "text" => "Evidence",
        "citations" => [%{"type" => "char_location"}]
      })

    assert {:error, %{type: :invalid_messages, message: reason}} =
             ChatModel.request_body(current, [Message.user([cited])])

    assert reason =~ "citations on user text"
    assert {:ok, _} = ChatModel.request_body(current, [Message.user([doc])])
  end

  test "Message Threads sends the beta header, returns the response ID, and accepts an empty continuation" do
    response = %{
      "id" => "msg_next",
      "model" => "claude-haiku-5-5",
      "type" => "message",
      "role" => "assistant",
      "content" => [%{"type" => "text", "text" => "done"}],
      "stop_reason" => "end_turn",
      "usage" => %{"input_tokens" => 2, "output_tokens" => 1}
    }

    model =
      Models.init_chat_model!("anthropic:claude-haiku-5-5",
        api_key: "fixture-key",
        transport: BeamWeaver.TestSupport.Conformance.Fakes.Transport,
        transport_opts: [parent: self(), body: response]
      )

    assert {:ok, %Message{id: "msg_next"}} =
             CoreChatModel.invoke(model, "start", thread: :create, trace?: false)

    assert_received {:fake_transport_request, create}
    assert create.json["thread"] == %{"type" => "create"}
    assert {"anthropic-beta", "message-threads-2026-08-12"} in create.headers
    refute Map.has_key?(create.json, "betas")

    assert {:ok, %Message{}} =
             CoreChatModel.invoke(model, [], thread: {:continue, "msg_next"}, trace?: false)

    assert_received {:fake_transport_request, continue}
    assert continue.json["thread"] == %{"type" => "continue", "previous_message_id" => "msg_next"}
    assert continue.json["messages"] == []
    refute Map.has_key?(continue.json, "system")
    refute Map.has_key?(continue.json, "tools")

    cached = Models.cached(model, BeamWeaver.Cache.ETS.new(visibility: :private))

    for _ <- 1..2 do
      assert {:ok, %Message{}} =
               CoreChatModel.invoke(cached, "start", extra_body: %{thread: %{type: :create}}, trace?: false)

      assert_received {:fake_transport_request, request}
      assert request.json["thread"] == %{"type" => "create"}
    end

    assert {:error, %{details: %{params: [:thread]}}} =
             ChatModel.request_body(model, [Message.system("changed"), Message.user("next")],
               thread: {:continue, "msg_next"}
             )

    assert {:error, %{details: %{params: [:thread]}}} =
             ChatModel.count_tokens(model, "next", thread: {:continue, "msg_next"})
  end

  test "Claude Fable and Mythos 5.2 use adaptive thinking and require a 5.2 advisor" do
    messages = [Message.user("hello")]

    for id <- ["claude-fable-5-2", "claude-mythos-5-2"] do
      model = Models.init_chat_model!("anthropic:#{id}")

      assert {:ok, body} =
               ChatModel.request_body(model, messages,
                 effort: :high,
                 tools: [Tools.advisor(model: "claude-fable-5-2")]
               )

      assert body["model"] == id
      assert body["output_config"] == %{"effort" => "high"}
      assert [%{"model" => "claude-fable-5-2"}] = body["tools"]

      assert {:error, %{details: %{params: [:thinking]}}} =
               ChatModel.request_body(model, messages, thinking: %{type: :disabled})

      assert {:error, %{details: %{params: [:tool_choice]}}} =
               ChatModel.request_body(model, messages, tool_choice: :any)

      assert {:error, %{details: %{unsupported_advisor_models: ["claude-fable-5-1"]}}} =
               ChatModel.request_body(model, messages, tools: [Tools.advisor(model: "claude-fable-5-1")])
    end
  end

  test "Claude 5.1 thinking binding controls infer their beta and validate mismatch behavior" do
    model = ChatModel.new(model: "claude-fable-5-1")
    messages = [Message.user("hello")]

    for builder <- [
          &ChatModel.request_body/3,
          &BeamWeaver.Anthropic.ChatModel.RequestBuilder.count_tokens_body/3
        ] do
      assert {:ok, body} =
               builder.(model, messages,
                 betas: ["existing-beta"],
                 thinking: %{
                   type: :adaptive,
                   block_binding: %{prefix_mismatch_behavior: :drop_block}
                 }
               )

      assert body["thinking"] == %{
               "type" => "adaptive",
               "block_binding" => %{"prefix_mismatch_behavior" => "drop_block"}
             }

      assert Enum.sort(body["betas"]) ==
               Enum.sort(["existing-beta", "thinking-binding-controls-2026-08-01"])

      assert {:error, error} =
               builder.(model, messages,
                 thinking: %{
                   type: :adaptive,
                   block_binding: %{prefix_mismatch_behavior: :keep_block}
                 }
               )

      assert error.type == :unsupported_model_param
      assert error.details.field == "thinking.block_binding.prefix_mismatch_behavior"
      assert error.details.supported == [:error, :drop_block]

      for invalid <- [
            %{type: :adaptive, block_binding: %{}},
            %{type: :adaptive, block_binding: "invalid"},
            %{"type" => "adaptive", "block_binding" => %{"prefix_mismatch_behavior" => "keep"}}
          ] do
        assert {:error, invalid_error} = builder.(model, messages, thinking: invalid)
        assert invalid_error.type == :unsupported_model_param
        assert invalid_error.details.field == "thinking.block_binding.prefix_mismatch_behavior"
      end

      assert {:error, shape_error} = builder.(model, messages, thinking: "adaptive")
      assert shape_error.type == :unsupported_model_param
      assert shape_error.details.expected == :map
    end
  end

  test "Claude Fable 5.1 and Mythos 5.1 combine native structured output with tools" do
    schema = %{
      "title" => "LookupResponse",
      "type" => "object",
      "required" => ["answer"],
      "properties" => %{"answer" => %{"type" => "string"}}
    }

    lookup_tool =
      Tool.from_function!(
        name: "lookup",
        description: "Look up a value.",
        input_schema: %{"type" => "object", "properties" => %{}},
        handler: fn args, _opts -> args end
      )

    for model_id <- ["claude-fable-5-1", "claude-mythos-5-1"] do
      model = ChatModel.new(model: model_id)

      assert %StructuredOutput.ProviderStrategy{} =
               strategy =
               StructuredOutput.effective_strategy(
                 StructuredOutput.auto(schema),
                 model,
                 [lookup_tool]
               )

      opts = Keyword.merge([tools: [lookup_tool]], StructuredOutput.provider_opts(strategy))

      assert {:ok, body} = ChatModel.request_body(model, [Message.user("look it up")], opts)

      assert body["output_config"]["format"] == %{
               "type" => "json_schema",
               "schema" => Map.put(schema, "additionalProperties", false)
             }

      assert [%{"name" => "lookup"}] = body["tools"]
      refute Map.has_key?(body, "tool_choice")
    end
  end

  test "Claude 5.1 validation follows per-call model overrides" do
    messages = [Message.user("hello")]
    fable_5 = ChatModel.new(model: "claude-fable-5")
    fable_5_1 = ChatModel.new(model: "claude-fable-5-1")

    for builder <- [
          &ChatModel.request_body/3,
          &BeamWeaver.Anthropic.ChatModel.RequestBuilder.count_tokens_body/3
        ] do
      assert {:error, error} =
               builder.(fable_5, messages,
                 model: "claude-fable-5-1",
                 tool_choice: :any
               )

      assert error.type == :unsupported_model_param
      assert error.details.model == "claude-fable-5-1"

      assert {:ok, body} =
               builder.(fable_5_1, messages,
                 model: "claude-fable-5",
                 tool_choice: :any
               )

      assert body["model"] == "claude-fable-5"
      assert body["tool_choice"] == %{"type" => "any"}
    end

    assert {:ok, haiku_body} =
             ChatModel.request_body(fable_5_1, messages, model: "claude-haiku-4-5-20251001")

    assert haiku_body["model"] == "claude-haiku-4-5-20251001"
    assert haiku_body["max_tokens"] == 64_000
  end

  test "per-call model overrides drive full invocation capabilities and response metadata" do
    schema = %{
      "title" => "answer",
      "type" => "object",
      "required" => ["value"],
      "properties" => %{"value" => %{"type" => "string"}}
    }

    model =
      ChatModel.new(
        model: "claude-haiku-4-5-20251001",
        api_key: "anthropic-secret",
        transport: BeamWeaver.TestSupport.Conformance.Fakes.Transport,
        transport_opts: [
          parent: self(),
          expect: %{
            method: :post,
            path: "/v1/messages",
            json: %{
              "model" => "claude-fable-5-1",
              "max_tokens" => 64_000,
              "messages" => [%{"role" => "user", "content" => "answer"}],
              "stream" => false,
              "output_config" => %{
                "format" => %{"type" => "json_schema", "schema" => Map.put(schema, "additionalProperties", false)}
              }
            }
          },
          body: %{
            "id" => "msg_override",
            "type" => "message",
            "role" => "assistant",
            "model" => "claude-fable-5-1",
            "content" => [%{"type" => "text", "text" => ~s({"value":"native"})}],
            "usage" => %{"input_tokens" => 1, "output_tokens" => 1}
          }
        ]
      )

    response_format = %{name: "answer", schema: schema}

    # The model's own profile has no native structured output.
    assert {:error, %Error{type: :unsupported_feature}} =
             CoreChatModel.invoke(model, [Message.user("answer")], response_format: response_format)

    refute_received {:fake_transport_request, _request}

    assert {:ok, %Message{} = response} =
             CoreChatModel.invoke(model, [Message.user("answer")],
               model: "claude-fable-5-1",
               response_format: response_format
             )

    assert response.metadata.parsed == %{"value" => "native"}
    assert response.response_metadata.model.requested_model == "claude-fable-5-1"
    assert response.response_metadata.model.profile_id == "claude-fable-5-1"
    assert_received {:fake_transport_request, _request}
  end

  test "raw extension maps cannot replace Anthropic-owned request fields" do
    messages = [Message.user("hello")]

    extension = %{
      model: "claude-fable-5-1",
      thinking: %{type: :disabled},
      tool_choice: %{type: :none},
      betas: ["unvalidated-beta"],
      extension_flag: true
    }

    # From the model and from the call.
    for {model, opts} <- [
          {ChatModel.new(model: "claude-fable-5", extra_body: extension), [tool_choice: :any]},
          {ChatModel.new(model: "claude-fable-5"), [tool_choice: :any, extra_body: extension]}
        ] do
      assert {:ok, body} = ChatModel.request_body(model, messages, opts)
      assert body["model"] == "claude-fable-5"
      assert body["tool_choice"] == %{"type" => "any"}
      refute Map.has_key?(body, "thinking")
      refute "unvalidated-beta" in List.wrap(body["betas"])
      assert body["extension_flag"] == true
    end
  end

  test "string-keyed custom profile extras enforce Claude compatibility rules" do
    profile = %{
      provider: :anthropic,
      id: "claude-custom-5-1",
      max_input_tokens: 1_000_000,
      max_output_tokens: 128_000,
      supported_params: :unknown,
      extra: %{
        "thinking_always_on" => true,
        "thinking_mode" => "adaptive_only",
        "sampling_controls" => "restricted",
        "prefilled_model_turns" => false,
        "tool_choice_modes" => ["auto", "none"]
      }
    }

    model = ChatModel.new(model: "claude-custom-5-1", profile: profile)

    assert {:error, error} =
             ChatModel.request_body(model, [Message.user("hello")], thinking: %{type: :disabled})

    assert error.details.reason == "Thinking is always on for this Claude model"

    assert {:error, prefill_error} =
             ChatModel.request_body(model, [Message.user("hello"), Message.assistant("prefill")])

    assert prefill_error.type == :invalid_message

    assert {:error, tool_error} =
             ChatModel.request_body(model, [Message.user("hello")], tool_choice: :any)

    assert tool_error.details.supported == ["auto", "none"]
  end

  test "Claude Fable 5.1 and Mythos 5.1 reject final assistant prefills" do
    tool_call = %ToolCall{id: "call-1", name: "lookup", args: %{"q" => "beam"}}

    for model_id <- ["claude-fable-5-1", "claude-mythos-5-1"],
        final_message <- [
          Message.assistant("Answer:"),
          Message.assistant(""),
          Message.assistant("", tool_calls: [tool_call])
        ] do
      model = ChatModel.new(model: model_id)
      messages = [Message.user("Complete this"), final_message]

      for builder <- [
            &ChatModel.request_body/3,
            &BeamWeaver.Anthropic.ChatModel.RequestBuilder.count_tokens_body/3
          ] do
        assert {:error, error} = builder.(model, messages, [])
        assert error.type == :invalid_message
        assert error.details.model == model_id
        assert error.details.role == :assistant
        assert error.details.requirement == :final_user_tool_or_system_turn
      end
    end

    # Claude 4.6 and later reject a prefilled reply. Earlier models take one.
    for model_id <- ["claude-sonnet-4-6", "claude-opus-4-8", "claude-opus-5", "claude-sonnet-5", "claude-fable-5"] do
      assert {:error, %{type: :invalid_message}} =
               ChatModel.request_body(
                 ChatModel.new(model: model_id),
                 [Message.user("Complete this"), Message.assistant("Answer:")]
               )
    end

    assert {:ok, _body} =
             ChatModel.request_body(
               ChatModel.new(model: "claude-haiku-4-5"),
               [Message.user("Complete this"), Message.assistant("Answer:")]
             )
  end

  test "stream and stream_response consume Anthropic SSE fixtures" do
    body = """
    event: message_start
    data: {"type":"message_start","message":{"id":"msg_stream","type":"message","role":"assistant","model":"claude-haiku-4-5-20251001","content":[],"usage":{"input_tokens":1}}}

    event: content_block_start
    data: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}

    event: content_block_delta
    data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"po"}}

    event: content_block_delta
    data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"ng"}}

    event: message_delta
    data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":1}}
    """

    model =
      ChatModel.new(
        api_key: "anthropic-secret",
        transport: BeamWeaver.TestSupport.Conformance.Fakes.Transport,
        transport_opts: [
          expect: %{
            method: :post,
            path: "/v1/messages",
            json: %{
              "model" => "claude-haiku-4-5-20251001",
              "max_tokens" => 64_000,
              "messages" => [%{"role" => "user", "content" => "stream"}],
              "stream" => true
            }
          },
          headers: [
            {"content-type", "text/event-stream"},
            {"request-id", "req-anthropic-stream"}
          ],
          body: body
        ]
      )

    assert {:ok, chunks} = ChatModel.stream(model, [Message.user("stream")])
    assert Enum.join(chunks) == "pong"

    assert {:ok, response} = ChatModel.stream_response(model, [Message.user("stream")])
    assert Message.text(response) == "pong"
    assert response.status == "end_turn"
    assert response.response_metadata.headers.request_id == "req-anthropic-stream"
  end

  test "stream_typed_events uses Anthropic's typed SSE parser" do
    body = """
    event: content_block_delta
    data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"pong"}}
    """

    model =
      ChatModel.new(
        api_key: "anthropic-secret",
        transport: BeamWeaver.TestSupport.Conformance.Fakes.Transport,
        transport_opts: [
          expect: %{method: :post, path: "/v1/messages"},
          headers: [{"content-type", "text/event-stream"}],
          body: body
        ]
      )

    assert {:ok, stream} =
             CoreChatModel.stream_typed_events(model, [Message.user("stream")])

    events = Enum.to_list(stream)

    assert Enum.any?(events, &match?(%{event: %BeamWeaver.Stream.Events.Token{text: "pong"}}, &1))
    assert Enum.all?(events, &(&1.metadata.provider == :anthropic))
  end

  test "stream_exact_typed_events dispatches the persisted request bytes unchanged" do
    exact_body = "{\n  \"stream\": true, \"model\": \"persisted-model\"\n}\n"

    response_body = """
    event: content_block_delta
    data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"pong"}}
    """

    model =
      ChatModel.new(
        api_key: "anthropic-secret",
        transport: BeamWeaver.TestSupport.Conformance.Fakes.Transport,
        transport_opts: [
          parent: self(),
          expect: %{method: :post, path: "/v1/messages"},
          headers: [{"content-type", "text/event-stream"}],
          body: response_body
        ]
      )

    assert {:ok, stream} = CoreChatModel.stream_exact_typed_events(model, exact_body)
    assert Enum.any?(stream, &match?(%{event: %BeamWeaver.Stream.Events.Token{text: "pong"}}, &1))

    assert_receive {:fake_transport_request, %BeamWeaver.Transport.Request{body: ^exact_body, json: nil}}
  end

  test "count_tokens uses Anthropic count_tokens endpoint" do
    model =
      ChatModel.new(
        api_key: "anthropic-secret",
        transport: BeamWeaver.TestSupport.Conformance.Fakes.Transport,
        transport_opts: [
          expect: %{
            method: :post,
            path: "/v1/messages/count_tokens",
            json: %{
              "model" => "claude-haiku-4-5-20251001",
              "messages" => [%{"role" => "user", "content" => "hello"}]
            }
          },
          body: %{"input_tokens" => 7}
        ]
      )

    assert {:ok, 7} = ChatModel.count_tokens(model, [Message.user("hello")])
  end

  test "Anthropic prompt-length HTTP errors are normalized as context overflow" do
    model =
      ChatModel.new(
        api_key: "test-key",
        transport: BeamWeaver.TestSupport.Conformance.Fakes.Transport,
        transport_opts: [
          expect: %{method: :post, path: "/v1/messages"},
          status: 400,
          body: %{
            "error" => %{
              "type" => "invalid_request_error",
              "message" => "prompt is too long: 1 > 0"
            }
          }
        ]
      )

    assert {:error, %Error{type: :context_overflow} = error} =
             CoreChatModel.invoke(model, [Message.user("test")])

    assert error.details.status == 400
    assert error.details.error["type"] == "invalid_request_error"
    assert error.message =~ "prompt is too long"
  end

  # Anthropic's request metadata has one field, `user_id`, a string of at
  # most 512 characters. Anything else fails before the request, both when
  # the model is created and on a call.
  describe "metadata" do
    for {name, metadata, message} <- [
          {"another key", %{user_id: "user_123", source: :summarization},
           "Anthropic metadata takes only :user_id, not :source"},
          {"another string key", %{"tenant" => "acme"}, ~s(Anthropic metadata takes only :user_id, not "tenant")},
          {"a user_id that isn't a string", %{user_id: 123}, "Anthropic metadata :user_id must be a string"},
          {"a user_id longer than 512 characters", %{user_id: String.duplicate("u", 513)},
           "Anthropic metadata :user_id takes at most 512 characters"},
          {"a keyword list", [user_id: "user_123"], "Anthropic metadata must be a map with only :user_id"}
        ] do
      test "with #{name} fails before the request" do
        metadata = unquote(Macro.escape(metadata))

        assert {:error, %Error{type: :unsupported_model_param, message: unquote(message)} = error} =
                 Models.init_chat_model("anthropic:claude-haiku-4-5", api_key: "k", metadata: metadata)

        assert %{provider: :anthropic, model: "claude-haiku-4-5", params: [:metadata]} = error.details

        model =
          Models.init_chat_model!("anthropic:claude-haiku-4-5",
            api_key: "k",
            transport: BeamWeaver.TestSupport.Conformance.Fakes.Transport,
            transport_opts: [parent: self()]
          )

        assert {:error, %Error{type: :unsupported_model_param, message: unquote(message)}} =
                 CoreChatModel.invoke(model, [Message.user("ping")], metadata: metadata)

        refute_received {:fake_transport_request, _request}
      end
    end

    test "a model's own metadata is checked on every call" do
      model = ChatModel.new(model: "claude-haiku-4-5", metadata: %{tenant: "acme"})

      assert {:error, %Error{message: "Anthropic metadata takes only :user_id, not :tenant"} = error} =
               ChatModel.request_body(model, [Message.user("ping")])

      assert error.details.keys == [:tenant]
    end

    test "a user_id, set on the model or on the call, goes through" do
      model = Models.init_chat_model!("anthropic:claude-haiku-4-5", api_key: "k", metadata: %{user_id: "user_123"})

      assert {:ok, %{"metadata" => %{"user_id" => "user_123"}}} = ChatModel.request_body(model, [Message.user("ping")])

      assert {:ok, %{"metadata" => %{"user_id" => "user_456"}}} =
               ChatModel.request_body(model, [Message.user("ping")], metadata: %{"user_id" => "user_456"})

      assert {:ok, %{"metadata" => %{"user_id" => nil}}} =
               ChatModel.request_body(model, [Message.user("ping")], metadata: %{user_id: nil})
    end

    test "a user_id of 512 characters goes through, however many bytes they take" do
      # "é" is two bytes.
      user_id = String.duplicate("é", 512)
      model = Models.init_chat_model!("anthropic:claude-haiku-4-5", api_key: "k", metadata: %{user_id: user_id})

      assert {:ok, %{"metadata" => %{"user_id" => ^user_id}}} = ChatModel.request_body(model, [Message.user("ping")])
    end
  end

  test "linked billing sends billing_policy and its beta header" do
    model = ChatModel.new(model: "claude-sonnet-5-5")
    messages = [Message.user("hello")]

    for policy <- [:user_profile, "user_profile", %{bill_to: :user_profile}] do
      assert {:ok, body} =
               ChatModel.request_body(model, messages, billing_policy: policy, user_profile_id: "uprof_01")

      assert body["billing_policy"] == %{"type" => "billing_policy", "bill_to" => "user_profile"}
      assert "user-profiles-billing-2026-10-01" in body["betas"]
    end

    billed = ChatModel.new(model: "claude-sonnet-5-5", billing_policy: :self)
    assert {:ok, %{"billing_policy" => %{"bill_to" => "self"}}} = ChatModel.request_body(billed, messages)

    assert {:ok, body} = ChatModel.request_body(model, messages)
    refute Map.has_key?(body, "billing_policy")
    refute Map.has_key?(body, "betas")

    assert {:error, error} = ChatModel.request_body(model, messages, billing_policy: :customer)
    assert error.details.params == [:billing_policy]
  end

  test "mcp-client-2026-11-21 is sent as the only MCP connector header" do
    model = ChatModel.new(model: "claude-opus-5-5")
    servers = [%{type: "url", url: "https://mcp.example.test/mcp", name: "mcp"}]
    toolset = Tools.mcp_toolset(mcp_server_name: "mcp", tools: [%{name: "chart"}])

    assert {:ok, body} =
             ChatModel.request_body(model, [Message.user("chart it")],
               mcp_servers: servers,
               tools: [toolset],
               betas: ["mcp-client-2026-11-21"]
             )

    assert Enum.filter(body["betas"], &String.starts_with?(&1, "mcp-client-")) == ["mcp-client-2026-11-21"]

    assert {:ok, body} =
             ChatModel.request_body(model, [Message.user("chart it")], mcp_servers: servers, tools: [toolset])

    assert Enum.filter(body["betas"], &String.starts_with?(&1, "mcp-client-")) == ["mcp-client-2026-09-15"]
  end

  test "adaptive thinking keeps a forced tool choice and extended thinking drops it" do
    tool = %{name: "lookup", description: "Look up.", input_schema: %{"type" => "object"}}
    messages = [Message.user("look it up")]

    for id <- ["claude-opus-5", "claude-sonnet-5", "claude-fable-5", "claude-opus-4-8", "claude-haiku-5-5"] do
      model = ChatModel.new(model: id)
      assert ChatModel.forced_tool_choice?(model, effort: :high)

      assert {:ok, body} = ChatModel.request_body(model, messages, tools: [tool], tool_choice: :any, effort: :high)
      assert body["thinking"]["type"] == "adaptive"
      assert body["tool_choice"] == %{"type" => "any"}
    end

    extended = ChatModel.new(model: "claude-sonnet-4-6", thinking: %{type: :enabled, budget_tokens: 2_048})
    refute ChatModel.forced_tool_choice?(extended, [])
    assert {:ok, body} = ChatModel.request_body(extended, messages, tools: [tool], tool_choice: :any)
    refute Map.has_key?(body, "tool_choice")

    refute ChatModel.forced_tool_choice?(ChatModel.new(model: "claude-opus-5-5"), [])
  end

  test "the Claude catalog follows Anthropic's lifecycle and model tables" do
    fetch = &BeamWeaver.Models.ProfileRegistry.fetch(:anthropic, &1)

    assert {:ok, sonnet_5} = fetch.("claude-sonnet-5")
    assert sonnet_5.release_date == "2026-06-30"
    assert sonnet_5.extra.retirement_not_before == "2027-06-30"

    for {id, minimum} <- [
          {"claude-fable-5", 512},
          {"claude-mythos-5", 512},
          {"claude-opus-4-8", 1024},
          {"claude-opus-4-7", 2048},
          {"claude-opus-4-6", 4096},
          {"claude-sonnet-4-6", 1024},
          {"claude-haiku-4-5", 4096}
        ] do
      assert {:ok, %{extra: %{prompt_cache_min_tokens: ^minimum}}} = fetch.(id)
    end

    for id <- ["claude-fable-5", "claude-mythos-5"] do
      assert {:error, error} =
               ChatModel.request_body(ChatModel.new(model: id), [Message.user("hi")], thinking: %{type: :disabled})

      assert error.details.params == [:thinking]
    end

    assert {:ok, %{extra: %{availability: :verified_access, server_side_fallbacks: false}}} = fetch.("claude-mythos-5")
    assert {:ok, %{extra: %{availability: :verified_access}}} = fetch.("claude-mythos-5-1")

    assert {:ok, %{extra: fable}} = fetch.("claude-fable-5-2")
    refute Map.has_key?(fable, :batch_max_output_tokens)
    assert {:ok, %{extra: %{batch_max_output_tokens: 300_000}}} = fetch.("claude-opus-5-5")
    assert {:ok, %{extra: %{batch_max_output_tokens: 300_000}}} = fetch.("claude-sonnet-4-6")

    for {id, replacement, message} <- [
          {"claude-sonnet-4-20250514", "claude-sonnet-5-5", "Anthropic model is retired"},
          {"claude-opus-4", "claude-opus-4-8", "Anthropic model is retired"},
          {"claude-3-7-sonnet-20250219", "claude-sonnet-5-5", "Anthropic model is retired"},
          {"claude-sonnet-4-5", "claude-sonnet-5-6", "Anthropic model is retired"},
          {"claude-opus-4-5", "claude-opus-5-6", "Anthropic model is deprecated"}
        ] do
      assert {:error, %Error{type: :deprecated_model, message: ^message} = error} = fetch.(id)
      assert error.details.replacement == replacement
    end

    assert {:error, %{details: %{deprecated_at: "2026-11-23", shutdown_date: "2027-01-22"}}} =
             fetch.("claude-opus-4-5-20251101")
  end
end
