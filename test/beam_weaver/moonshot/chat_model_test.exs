defmodule BeamWeaver.Moonshot.ChatModelTest do
  use ExUnit.Case

  alias BeamWeaver.Core.ChatModel, as: CoreChatModel
  alias BeamWeaver.Core.ContentBlock
  alias BeamWeaver.Core.Message
  alias BeamWeaver.Core.Tool
  alias BeamWeaver.Core.Messages.ToolCall
  alias BeamWeaver.Moonshot.ChatModel
  alias BeamWeaver.Moonshot.Client
  alias BeamWeaver.Core.Error
  alias BeamWeaver.Moonshot.Messages
  alias BeamWeaver.Moonshot.Tools
  alias BeamWeaver.Stream.Events

  defmodule SignedTransport do
    @behaviour BeamWeaver.Transport

    # Answers with Kimi's signature headers when the request carries a nonce.
    def request(request, opts) do
      send(Keyword.fetch!(opts, :parent), {:signed_request, request})
      signed? = Enum.any?(request.headers, fn {name, _value} -> name == "x-msh-request-nonce" end)

      headers =
        if signed?,
          do: [{"msh-request-timestamp", "1765000000000"}, {"msh-request-signature", "reqsigv1_abc"}],
          else: []

      body = BeamWeaver.JSON.encode!(Keyword.fetch!(opts, :reply))
      {:ok, BeamWeaver.Transport.Response.new(status: 200, headers: headers, body: body)}
    end

    def stream_reduce(_request, _opts, _acc, _reducer), do: raise("expected a plain request")
  end

  test "namespace and client constructors read Moonshot config defaults and derive endpoints" do
    BeamWeaver.TestSupport.ConfigHelper.put_config(:moonshot,
      api_key: "moonshot-secret",
      base_url: "https://proxy.test/v1"
    )

    model =
      BeamWeaver.Moonshot.chat_model(default_headers: [{"x-test-header", "beam-weaver-test"}])

    request = Client.request(%Client{endpoint: model.endpoint, api_key: model.api_key}, %{})

    assert model.endpoint == "https://proxy.test/v1/chat/completions"

    assert model.count_tokens_endpoint ==
             "https://proxy.test/v1/tokenizers/estimate-token-count"

    assert model.api_key == "moonshot-secret"
    assert {"authorization", "Bearer moonshot-secret"} in request.headers
    assert {"user-agent", "beam_weaver-moonshot/0.1"} in request.headers
  end

  test "model constructor accepts Moonshot base_url alias" do
    model = ChatModel.new(base_url: "https://proxy.test/v1")

    assert model.endpoint == "https://proxy.test/v1/chat/completions"
    assert model.count_tokens_endpoint == "https://proxy.test/v1/tokenizers/estimate-token-count"
  end

  test "request body encodes image and video input and rejects ordinary remote media URLs" do
    assert {:ok, body} =
             ChatModel.request_body(
               ChatModel.new(model: "kimi-k3.1-pro"),
               [
                 Message.user([
                   ContentBlock.text("inspect"),
                   ContentBlock.image(%{data: "image-bytes", mime_type: "image/png"}),
                   ContentBlock.video(%{url: "ms://file-video"})
                 ])
               ]
             )

    [message] = body["messages"]

    assert %{
             "type" => "image_url",
             "image_url" => %{"url" => "data:image/png;base64,image-bytes"}
           } in message["content"]

    assert %{"type" => "video_url", "video_url" => %{"url" => "ms://file-video"}} in message[
             "content"
           ]

    assert {:error, error} =
             ChatModel.request_body(
               ChatModel.new(model: "kimi-k3.1-pro"),
               [Message.user([ContentBlock.image(%{url: "https://example.test/image.png"})])]
             )

    assert error.type == :unsupported_feature
    assert error.details.feature == :image_url
  end

  test "request body rejects audio and file blocks instead of forwarding malformed parts" do
    assert {:error, audio_error} =
             ChatModel.request_body(ChatModel.new(model: "kimi-k3.1-pro"), [
               Message.user([ContentBlock.audio(%{data: "audio-bytes", mime_type: "audio/wav"})])
             ])

    assert audio_error.type == :unsupported_feature
    assert audio_error.details.feature == :audio_input

    assert {:error, file_error} =
             ChatModel.request_body(ChatModel.new(model: "kimi-k3.1-pro"), [
               Message.user([%{type: :file, file_id: "file_123"}])
             ])

    assert file_error.type == :unsupported_feature
    assert file_error.details.feature == :file_input
  end

  test "request body returns an error for citation and tool result blocks" do
    for block <- [
          ContentBlock.citation(%{url: "https://docs.test", title: "Docs", text: "cited"}),
          ContentBlock.tool_result(%{tool_call_id: "call_1", content: "ok"})
        ] do
      reply = Message.new!(:assistant, [ContentBlock.text("Answer"), block])

      assert {:error, %Error{type: :unsupported_feature} = error} =
               ChatModel.request_body(ChatModel.new(model: "kimi-k3.1-pro"), [
                 Message.user("question"),
                 reply,
                 Message.user("follow-up")
               ])

      assert error.details.feature == block.type
    end
  end

  test "K3 uses reasoning_effort, fixed sampling, and required tool choice" do
    tool = %Tool{
      name: "lookup_weather",
      description: "Lookup weather",
      input_schema: %{
        "type" => "object",
        "properties" => %{"city" => %{"type" => "string"}}
      },
      handler: fn _args, _opts -> {:ok, "ok"} end
    }

    assert {:ok, body} =
             ChatModel.request_body(ChatModel.new(model: "kimi-k3"), [Message.user("weather")],
               reasoning_effort: :max,
               tool_choice: :required,
               tools: [tool],
               temperature: 1.0,
               top_p: 0.95,
               n: 1,
               presence_penalty: 0,
               frequency_penalty: 0
             )

    assert body["model"] == "kimi-k3"
    assert body["reasoning_effort"] == "max"
    assert body["tool_choice"] == "required"
    refute Map.has_key?(body, "thinking")

    for effort <- [:low, :high] do
      assert {:ok, body} =
               ChatModel.request_body(ChatModel.new(model: "kimi-k3"), [Message.user("hi")], reasoning_effort: effort)

      assert body["reasoning_effort"] == Atom.to_string(effort)
    end

    assert {:error, effort_error} =
             ChatModel.request_body(ChatModel.new(model: "kimi-k3"), [Message.user("hi")], reasoning_effort: :medium)

    assert effort_error.type == :unsupported_model_param
    assert effort_error.details.param == :reasoning_effort

    assert {:error, thinking_error} =
             ChatModel.request_body(ChatModel.new(model: "kimi-k3"), [Message.user("hi")], thinking: %{type: :enabled})

    assert thinking_error.type == :unsupported_model_param
    assert thinking_error.details.params == [:thinking]

    assert {:error, specified_tool_error} =
             ChatModel.request_body(ChatModel.new(model: "kimi-k3"), [Message.user("hi")],
               tool_choice: %{type: :function, function: %{name: "lookup_weather"}}
             )

    assert specified_tool_error.type == :unsupported_model_param
    assert specified_tool_error.details.param == :tool_choice
    assert specified_tool_error.details.supported == ["auto", "none", "required"]

    assert {:error, missing_tool_error} =
             ChatModel.request_body(ChatModel.new(model: "kimi-k3"), [Message.user("hi")], tool_choice: :required)

    assert missing_tool_error.type == :invalid_request
    assert missing_tool_error.details.param == :tool_choice
  end

  test "cache TTL, log probabilities and predicted output reach the provider" do
    model =
      ChatModel.new(
        model: "kimi-k3",
        prompt_cache_options: %{mode: "implicit", ttl: "5m"},
        logprobs: true,
        top_logprobs: 3,
        prediction: %{type: :content, content: "expected answer"},
        api_key: "test-key",
        transport: BeamWeaver.TestSupport.Conformance.Fakes.Transport,
        transport_opts: [parent: self(), body: %{"choices" => [%{"message" => %{"content" => "answer"}}]}]
      )

    assert {:ok, _reply} =
             CoreChatModel.invoke(model, "finish", prompt_cache_options: %{mode: "implicit", ttl: "1h"})

    assert_received {:fake_transport_request, request}
    body = request.json
    assert body["prompt_cache_options"] == %{"mode" => "implicit", "ttl" => "1h"}
    assert body["logprobs"] == true
    assert body["top_logprobs"] == 3
    assert body["prediction"] == %{"type" => "content", "content" => "expected answer"}
  end

  test "K3 dynamically loads tools through contentless system messages" do
    tool = %Tool{
      name: "calculate",
      description: "Evaluate an expression",
      input_schema: %{
        "type" => "object",
        "properties" => %{"expression" => %{"type" => "string"}}
      },
      handler: fn _args, _opts -> {:ok, "ok"} end
    }

    dynamic_message =
      Tools.dynamic_message([tool])

    assert [%{"function" => %{"name" => "calculate"}}] =
             dynamic_message.metadata.moonshot_dynamic_tools

    assert {:ok, body} =
             ChatModel.request_body(ChatModel.new(model: "kimi-k3"), [
               Message.user("calculate 23 * 47"),
               dynamic_message
             ])

    assert %{"role" => "system", "tools" => [tool]} = List.last(body["messages"])
    refute Map.has_key?(List.last(body["messages"]), "content")
    assert get_in(tool, ["function", "name"]) == "calculate"

    invalid_message =
      Message.system("content is forbidden",
        metadata: %{moonshot_dynamic_tools: [tool]}
      )

    assert {:error, message_error} =
             ChatModel.request_body(ChatModel.new(model: "kimi-k3"), [invalid_message])

    assert message_error.type == :invalid_request
    assert message_error.details.feature == :dynamic_tool_loading
  end

  test "function tools and built-in web search are rendered with Kimi rules" do
    beam_weaver_tool = %Tool{
      name: "lookup_account",
      description: "Lookup an account",
      input_schema: %{
        "type" => "object",
        "properties" => %{"account_id" => %{"type" => "string"}},
        "required" => ["account_id"]
      },
      handler: fn _args, _opts -> {:ok, "ok"} end
    }

    function_tool = %{
      "type" => "function",
      "function" => %{
        "name" => "lookup_weather",
        "description" => "Lookup weather",
        "parameters" => %{"type" => "object", "properties" => %{}}
      }
    }

    assert {:ok, body} =
             ChatModel.request_body(
               ChatModel.new(model: "kimi-k3.1-pro"),
               [Message.user("search")],
               tools: [beam_weaver_tool, function_tool],
               tool_choice: :auto
             )

    assert [
             %{
               "type" => "function",
               "function" => %{
                 "name" => "lookup_account",
                 "parameters" => %{
                   "properties" => %{"account_id" => %{"type" => "string"}},
                   "required" => ["account_id"],
                   "type" => "object"
                 }
               }
             },
             ^function_tool
           ] = body["tools"]

    assert body["tool_choice"] == "auto"

    assert {:error, error} =
             ChatModel.request_body(
               ChatModel.new(model: "kimi-k3.1-pro"),
               [Message.user("search")],
               tools: [Tools.web_search()]
             )

    assert error.type == :unsupported_feature
    assert error.details.feature == :web_search
  end

  test "a Responses API built-in tool returns an :unsupported_feature error" do
    responses_tool = %{"type" => "web_search"}
    model = ChatModel.new(model: "kimi-k3", api_key: "moonshot-secret")

    assert {:error, %Error{type: :unsupported_feature} = error} =
             CoreChatModel.invoke(model, [Message.user("search")], tools: [responses_tool])

    assert error.details.provider == :moonshot
    assert error.details.tool_type == "web_search"

    dynamic_message = Message.system("", metadata: %{moonshot_dynamic_tools: [responses_tool]})

    assert {:error, %Error{type: :unsupported_feature}} =
             ChatModel.request_body(model, [Message.user("search"), dynamic_message])

    assert_raise ArgumentError, ~r/Responses API tool/, fn -> Tools.to_chat_tool(responses_tool) end
  end

  test "deprecated OpenAI function params are rejected" do
    assert {:error, error} =
             ChatModel.request_body(
               ChatModel.new(model: "kimi-k3.1-pro"),
               [Message.user("hi")],
               functions: []
             )

    assert error.type == :unsupported_model_param
    assert :functions in error.details.params
  end

  test "Chat Completions response preserves content, reasoning, tools, provider metadata, and cached tokens" do
    response = %{
      "id" => "chatcmpl_kimi",
      "model" => "kimi-k3.1-pro",
      "choices" => [
        %{
          "message" => %{
            "role" => "assistant",
            "content" => "I will call the tool.",
            "reasoning_content" => "Need current weather.",
            "tool_calls" => [
              %{
                "id" => "call_weather",
                "type" => "function",
                "function" => %{
                  "name" => "lookup_weather",
                  "arguments" => ~s({"city":"Paris"})
                }
              }
            ]
          },
          "finish_reason" => "tool_calls"
        }
      ],
      "usage" => %{
        "prompt_tokens" => 10,
        "completion_tokens" => 20,
        "total_tokens" => 30,
        "cached_tokens" => 6,
        "completion_tokens_details" => %{"reasoning_tokens" => 7}
      }
    }

    assert {:ok, message} = Messages.chat_response_to_message(response)
    assert Message.text(message) == "I will call the tool."

    assert [%{type: :reasoning, reasoning: "Need current weather."} | _] =
             message.content

    assert message.metadata.model_provider == "moonshot"
    assert message.metadata.reasoning_content == "Need current weather."
    assert message.status == "tool_calls"

    assert [%ToolCall{name: "lookup_weather", args: %{"city" => "Paris"}}] =
             message.tool_calls

    assert message.usage_metadata == %{
             input_tokens: 10,
             output_tokens: 20,
             total_tokens: 30,
             input_token_details: %{cache_read: 6},
             output_token_details: %{reasoning: 7}
           }
  end

  test "renders assistant tool call ids with the provider id used by following tool messages" do
    messages = [
      Message.assistant("",
        tool_calls: [
          %ToolCall{
            id: "task_0",
            provider_id: "task:0",
            call_id: "task:0",
            name: "task",
            args: %{"description" => "run subagent"}
          }
        ]
      ),
      Message.tool("done", tool_call_id: "task:0", name: "task")
    ]

    assert {:ok, moonshot_messages} = Messages.to_chat_messages(messages)

    assert [
             %{
               "role" => "assistant",
               "tool_calls" => [
                 %{
                   "id" => "task:0",
                   "function" => %{"name" => "task"}
                 }
               ]
             },
             %{"role" => "tool", "tool_call_id" => "task:0"}
           ] = moonshot_messages
  end

  test "invokes Moonshot Chat Completions through fake transport" do
    model =
      ChatModel.new(
        model: "kimi-k3.1-pro",
        api_key: "moonshot-secret",
        transport: BeamWeaver.TestSupport.Conformance.Fakes.Transport,
        transport_opts: [
          parent: self(),
          expect: %{
            method: :post,
            path: "/v1/chat/completions",
            json: %{
              "model" => "kimi-k3.1-pro",
              "messages" => [%{"role" => "user", "content" => "ping"}],
              "stream" => false
            }
          },
          body: %{
            "id" => "chatcmpl_kimi",
            "model" => "kimi-k3.1-pro",
            "choices" => [
              %{
                "message" => %{"role" => "assistant", "content" => "pong"},
                "finish_reason" => "stop"
              }
            ],
            "usage" => %{"prompt_tokens" => 1, "completion_tokens" => 1, "total_tokens" => 2}
          }
        ]
      )

    assert {:ok, response} = CoreChatModel.invoke(model, [Message.user("ping")])
    assert Message.text(response) == "pong"
    assert response.metadata.model_provider == "moonshot"
    assert response.usage_metadata == %{input_tokens: 1, output_tokens: 1, total_tokens: 2}
    assert response.response_metadata.model.provider == :moonshot

    assert_received {:fake_transport_request, request}
    assert {"authorization", "Bearer moonshot-secret"} in request.headers
  end

  test "stream_response reconstructs reasoning, text, tool calls, and usage" do
    body = """
    data: {"id":"chatcmpl_kimi","model":"kimi-k3.1-pro","choices":[{"index":0,"delta":{"reasoning_content":"plan "},"finish_reason":null}]}

    data: {"id":"chatcmpl_kimi","model":"kimi-k3.1-pro","choices":[{"index":0,"delta":{"content":"po"},"finish_reason":null}]}

    data: {"id":"chatcmpl_kimi","model":"kimi-k3.1-pro","choices":[{"index":0,"delta":{"content":"ng","tool_calls":[{"index":0,"id":"call_1","function":{"name":"lookup_weather","arguments":"{}"}}]},"finish_reason":null}]}

    data: {"id":"chatcmpl_kimi","model":"kimi-k3.1-pro","choices":[{"index":0,"delta":{},"finish_reason":"tool_calls"}],"usage":{"prompt_tokens":1,"completion_tokens":2,"total_tokens":3,"cached_tokens":1}}

    data: {"id":"chatcmpl_kimi","model":"kimi-k3.1-pro","choices":[],"usage":{"prompt_tokens":1,"completion_tokens":2,"total_tokens":3,"cached_tokens":1}}

    data: [DONE]
    """

    model =
      ChatModel.new(
        model: "kimi-k3.1-pro",
        api_key: "moonshot-secret",
        transport: BeamWeaver.TestSupport.Conformance.Fakes.Transport,
        transport_opts: [
          expect: %{
            method: :post,
            path: "/v1/chat/completions",
            json: %{
              "model" => "kimi-k3.1-pro",
              "messages" => [%{"role" => "user", "content" => "stream"}],
              "stream" => true,
              "stream_options" => %{"include_usage" => true}
            }
          },
          headers: [
            {"content-type", "text/event-stream"},
            {"msh-request-id", "req-moonshot-stream"},
            {"msh-org-id", "org-moonshot"}
          ],
          body: body
        ]
      )

    assert {:ok, response} = ChatModel.stream_response(model, [Message.user("stream")])
    assert Message.text(response) == "pong"
    assert response.metadata.model_provider == "moonshot"
    assert response.metadata.reasoning_content == "plan "
    assert response.status == "tool_calls"
    assert [%ToolCall{name: "lookup_weather", args: %{}}] = response.tool_calls
    assert response.usage_metadata.input_token_details.cache_read == 1
    assert response.response_metadata.headers.msh_request_id == "req-moonshot-stream"
    assert response.response_metadata.headers.msh_org_id == "org-moonshot"
  end

  test "K3 stream_response reads final usage nested under the choice" do
    body = """
    data: {"id":"chatcmpl_k3","model":"kimi-k3","choices":[{"index":0,"delta":{"reasoning_content":"brief thought"},"finish_reason":null}]}

    data: {"id":"chatcmpl_k3","model":"kimi-k3","choices":[{"index":0,"delta":{"content":"ok"},"finish_reason":null}]}

    data: {"id":"chatcmpl_k3","model":"kimi-k3","choices":[{"index":0,"delta":{},"finish_reason":"stop","usage":{"prompt_tokens":4,"completion_tokens":6,"total_tokens":10,"prompt_tokens_details":{"cached_tokens":2,"cache_write_tokens":1},"completion_tokens_details":{"reasoning_tokens":3}}}]}

    data: [DONE]
    """

    model =
      ChatModel.new(
        model: "kimi-k3",
        api_key: "moonshot-secret",
        transport: BeamWeaver.TestSupport.Conformance.Fakes.Transport,
        transport_opts: [
          expect: %{method: :post, path: "/v1/chat/completions"},
          headers: [
            {"content-type", "text/event-stream"},
            {"msh-usage-cache-write-tokens-1h", "1"}
          ],
          body: body
        ]
      )

    assert {:ok, response} = ChatModel.stream_response(model, [Message.user("stream")])
    assert Message.text(response) == "ok"

    assert response.usage_metadata == %{
             input_tokens: 4,
             output_tokens: 6,
             total_tokens: 10,
             input_token_details: %{
               cache_read: 2,
               cache_write: 1,
               ephemeral_5m_input_tokens: 0,
               ephemeral_1h_input_tokens: 1
             },
             output_token_details: %{reasoning: 3}
           }

    assert response.response_metadata.token_usage["total_tokens"] == 10
    assert response.response_metadata.headers.msh_usage_cache_write_tokens_1h == "1"
  end

  test "K3 non-stream response retains cache-write usage and TTL headers" do
    response = %{
      "id" => "chatcmpl_k3_cache",
      "model" => "kimi-k3",
      "choices" => [%{"message" => %{"content" => "ok"}, "finish_reason" => "stop"}],
      "usage" => %{
        "prompt_tokens" => 6,
        "completion_tokens" => 2,
        "prompt_tokens_details" => %{"cached_tokens" => 1, "cache_write_tokens" => 3}
      },
      "_beamweaver_response_header_metadata" => %{
        headers: %{
          msh_usage_cache_write_tokens_5m: "1",
          msh_usage_cache_write_tokens_1h: "2"
        }
      }
    }

    assert {:ok, message} = Messages.chat_response_to_message(response)

    assert message.usage_metadata.input_token_details == %{
             cache_read: 1,
             cache_write: 3,
             ephemeral_5m_input_tokens: 1,
             ephemeral_1h_input_tokens: 2
           }
  end

  test "stream_events returns envelopes tagged with Moonshot invocation metadata" do
    body = """
    data: {"id":"chatcmpl_kimi","model":"kimi-k3.1-pro","choices":[{"index":0,"delta":{"reasoning_content":"think"},"finish_reason":null}]}

    data: {"id":"chatcmpl_kimi","model":"kimi-k3.1-pro","choices":[{"index":0,"delta":{"content":"ok"},"finish_reason":null}]}

    data: {"id":"chatcmpl_kimi","model":"kimi-k3.1-pro","choices":[{"index":0,"delta":{},"finish_reason":"stop"}],"usage":{"prompt_tokens":1,"completion_tokens":1,"total_tokens":2}}

    data: [DONE]
    """

    model =
      ChatModel.new(
        model: "kimi-k3.1-pro",
        api_key: "moonshot-secret",
        transport: BeamWeaver.TestSupport.Conformance.Fakes.Transport,
        transport_opts: [
          expect: %{method: :post, path: "/v1/chat/completions"},
          headers: [{"content-type", "text/event-stream"}],
          body: body
        ]
      )

    assert {:ok, stream} = CoreChatModel.stream_events(model, [Message.user("events")])
    events = Enum.to_list(stream)

    assert Enum.any?(events, &match?(%{event: %Events.Token{text: "ok"}}, &1))
    assert Enum.any?(events, &(&1.metadata[:block_type] == :reasoning))
    assert Enum.all?(events, &(&1.metadata.provider == :moonshot))
    assert Enum.all?(events, &(&1.metadata.model_provider == :moonshot))
  end

  test "token counting uses Moonshot estimate endpoint" do
    model =
      ChatModel.new(
        model: "kimi-k3.1-pro",
        api_key: "moonshot-secret",
        transport: BeamWeaver.TestSupport.Conformance.Fakes.Transport,
        transport_opts: [
          expect: %{
            method: :post,
            path: "/v1/tokenizers/estimate-token-count",
            json: %{
              "model" => "kimi-k3.1-pro",
              "messages" => [%{"role" => "user", "content" => "count me"}]
            }
          },
          body: %{"data" => %{"total_tokens" => 4}}
        ]
      )

    assert {:ok, 4} = ChatModel.count_tokens(model, "count me")
  end

  test "Moonshot context_length_exceeded HTTP errors are normalized as context overflow" do
    model =
      ChatModel.new(
        api_key: "test-key",
        transport: BeamWeaver.TestSupport.Conformance.Fakes.Transport,
        transport_opts: [
          expect: %{method: :post, path: "/v1/chat/completions"},
          status: 400,
          body: %{
            "error" => %{
              "type" => "invalid_request_error",
              "message" => "Input token length too long",
              "code" => "context_length_exceeded"
            }
          }
        ]
      )

    assert {:error, %Error{type: :context_overflow} = error} =
             CoreChatModel.invoke(model, [Message.user("test")])

    assert error.details.status == 400
    assert error.details.code == "context_length_exceeded"
    assert error.details.error["type"] == "invalid_request_error"
  end

  test "Moonshot auth, quota, and overloaded HTTP errors get their types" do
    for {status, code, expected_type} <- [
          {401, "invalid_authentication_error", :authentication},
          {429, "exceeded_current_quota_error", :billing_exhausted},
          {503, "engine_overloaded_error", :server_error}
        ] do
      model =
        ChatModel.new(
          api_key: "test-key",
          transport: BeamWeaver.TestSupport.Conformance.Fakes.Transport,
          transport_opts: [
            expect: %{method: :post, path: "/v1/chat/completions"},
            status: status,
            body: %{
              "error" => %{
                "type" => "api_error",
                "message" => "failed",
                "code" => code
              }
            }
          ]
        )

      assert {:error, %Error{type: ^expected_type} = error} =
               CoreChatModel.invoke(model, [Message.user("test")])

      assert error.details.status == status
      assert error.details.code == code
    end
  end

  test "Moonshot quota errors named in the error type are not retried" do
    for status <- [429, 403] do
      model =
        ChatModel.new(
          api_key: "test-key",
          transport: BeamWeaver.TestSupport.Conformance.Fakes.Transport,
          transport_opts: [
            status: status,
            body: %{
              "error" => %{
                "type" => "exceeded_current_quota_error",
                "message" => "Your account is suspended, please check your plan and billing details"
              }
            }
          ]
        )

      assert {:error, %Error{type: :billing_exhausted} = error} = CoreChatModel.invoke(model, [Message.user("test")])
      assert error.details.retryable == false
      refute BeamWeaver.RetryPredicates.transient?(error)
    end
  end

  test "a request nonce is sent as a header and the reply keeps its signature for verification" do
    nonce = Client.request_nonce()
    assert nonce =~ ~r/^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/
    refute nonce == Client.request_nonce()

    reply = %{
      "id" => "chatcmpl-1",
      "model" => "kimi-k3.1-pro",
      "choices" => [
        %{"index" => 0, "message" => %{"role" => "assistant", "content" => "Hello."}, "finish_reason" => "stop"}
      ],
      "usage" => %{"prompt_tokens" => 3, "completion_tokens" => 2, "total_tokens" => 5}
    }

    transport = [transport: SignedTransport, transport_opts: [parent: self(), reply: reply]]

    for model <- [
          ChatModel.new([api_key: "kimi-secret"] ++ transport),
          BeamWeaver.Moonshot.ResponsesModel.new([api_key: "kimi-secret"] ++ transport)
        ] do
      {:ok, body} = model.__struct__.request_body(model, [Message.user("Hello")], request_nonce: nonce)
      refute Map.has_key?(body, "request_nonce")
    end

    model = ChatModel.new([api_key: "kimi-secret"] ++ transport)
    assert {:ok, message} = CoreChatModel.invoke(model, "Hello", request_nonce: nonce)
    assert_received {:signed_request, request}
    assert {"x-msh-request-nonce", nonce} in request.headers

    assert message.response_metadata.request_signature == %{
             nonce: nonce,
             timestamp: 1_765_000_000_000,
             signature: "reqsigv1_abc",
             model: "kimi-k3.1-pro"
           }

    assert {:ok, unsigned} = CoreChatModel.invoke(model, "Hello")
    assert_received {:signed_request, request}
    refute Enum.any?(request.headers, fn {name, _value} -> name == "x-msh-request-nonce" end)
    refute Map.has_key?(unsigned.response_metadata, :request_signature)

    client =
      Client.new(
        api_key: "kimi-secret",
        transport: BeamWeaver.TestSupport.Conformance.Fakes.Transport,
        transport_opts: [parent: self(), body: %{"valid" => true}]
      )

    assert {:ok, %{"valid" => true}} = Client.verify_signature(client, message.response_metadata.request_signature)
    assert_received {:fake_transport_request, request}
    assert request.url == "https://api.moonshot.ai/v1/signatures/verify"

    assert request.json == %{
             "nonce" => nonce,
             "timestamp" => 1_765_000_000_000,
             "model" => "kimi-k3.1-pro",
             "signature" => "reqsigv1_abc"
           }
  end
end
