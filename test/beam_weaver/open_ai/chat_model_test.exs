defmodule BeamWeaver.OpenAI.ChatModelTest do
  use ExUnit.Case

  alias BeamWeaver.Core.ChatModel, as: CoreChatModel
  alias BeamWeaver.Core.Message
  alias BeamWeaver.Core.Messages.ToolCall
  alias BeamWeaver.Core.Tool
  alias BeamWeaver.Models
  alias BeamWeaver.Models.ParamPolicy
  alias BeamWeaver.Models.Profile
  alias BeamWeaver.OpenAI.ChatModel
  alias BeamWeaver.OpenAI.Messages
  alias BeamWeaver.OpenAI.Responses
  alias BeamWeaver.OpenAI.ToolCalling
  alias BeamWeaver.Tokenizer.Approximate
  alias BeamWeaver.Tracing

  setup do
    Tracing.clear()

    on_exit(fn ->
      Tracing.clear()
    end)

    :ok
  end

  def handle_param_warning(event, measurements, metadata, parent) do
    send(parent, {:param_warning, event, measurements, metadata})
  end

  test "constructor accepts native model options and streaming intent" do
    assert %ChatModel{model: "foo"} = model = ChatModel.new(model: "foo")
    assert ChatModel.model_name(model) == "foo"

    assert %ChatModel{max_tokens: 10, max_completion_tokens: 10} =
             ChatModel.new(max_completion_tokens: 10)

    assert %ChatModel{max_tokens: 7, max_completion_tokens: nil} = ChatModel.new(max_tokens: 7)

    assert %ChatModel{endpoint: "https://example.test/v1/responses"} =
             ChatModel.new(endpoint: "https://example.test/v1/responses")

    streaming = ChatModel.new(model: "foo", streaming: true)
    assert ChatModel.should_stream?(streaming, async_api: true)
    assert ChatModel.should_stream?(streaming, async_api: false)
    refute ChatModel.should_stream?(%ChatModel{}, async_api: true)
    assert ChatModel.should_stream?(%ChatModel{}, stream: true)
  end

  test "token counting includes message structure, media, tools, and tokenizer fallback" do
    messages = [
      Message.user([
        %{"type" => "text", "text" => "look here"},
        %{"type" => "image_url", "image_url" => %{"url" => "https://example.test/a.png"}},
        %{"type" => "input_audio", "data" => "AAAA"}
      ]),
      Message.assistant("using tool",
        name: "assistant",
        tool_calls: [%ToolCall{id: "call-1", name: "lookup", args: %{"q" => "beam"}}]
      ),
      Message.tool("result", tool_call_id: "call-1")
    ]

    model = ChatModel.new(model: "gpt-5.4-mini", tokenizer: %Approximate{mode: :words})

    assert {:ok, tokenized} =
             ChatModel.count_tokens(model, messages,
               tokens_per_image: 85,
               tokens_per_audio: 120,
               tools: [%{"type" => "function", "function" => %{"name" => "lookup"}}]
             )

    assert tokenized > 220

    no_tokenizer = ChatModel.new(model: "local-test-model", profile: %{tokenizer: nil})
    assert {:ok, approximate} = ChatModel.count_tokens(no_tokenizer, messages, [])
    assert approximate > 100

    assert {:ok, 2} = ChatModel.count_tokens(model, "plain text", [])
  end

  test "invokes the Responses API through a replay cassette and decodes assistant text" do
    request_body = %{
      "model" => "gpt-5.4-mini",
      "input" => [
        %{"type" => "message", "role" => "user", "content" => "ping"}
      ],
      "stream" => false
    }

    response_body = %{
      "id" => "resp_replay",
      "model" => "gpt-5.4-mini",
      "output" => [
        %{
          "type" => "message",
          "content" => [
            %{"type" => "output_text", "text" => "pong from replay"}
          ]
        }
      ]
    }

    cassette_path = write_gzip_cassette(request_body, BeamWeaver.JSON.encode!(response_body))
    model = replay_model(cassette_path)

    assert {:ok, %Message{role: :assistant} = response} =
             CoreChatModel.invoke(model, [Message.user("ping")])

    assert Message.text(response) == "pong from replay"
    assert response.metadata.id == "resp_replay"
  end

  test "provider invoke forwards request metadata into the Responses API request" do
    request_body = %{
      "model" => "gpt-5.4-mini",
      "input" => [
        %{"type" => "message", "role" => "user", "content" => "async ping"}
      ],
      "stream" => false,
      "metadata" => %{"request_id" => "async_1"}
    }

    response_body = %{
      "id" => "resp_async",
      "output" => [
        %{
          "type" => "message",
          "content" => [%{"type" => "output_text", "text" => "async pong"}]
        }
      ]
    }

    model =
      replay_model(write_gzip_cassette(request_body, BeamWeaver.JSON.encode!(response_body)))

    assert {:ok, response} = ChatModel.invoke(model, [Message.user("async ping")], metadata: %{request_id: "async_1"})
    assert Message.text(response) == "async pong"
    assert response.metadata.id == "resp_async"
  end

  test "Responses API maps context-window provider errors to tagged overflow errors" do
    model = context_overflow_model()

    assert {:error, %BeamWeaver.Core.Error{type: :context_overflow} = error} =
             CoreChatModel.invoke(model, [Message.user("test")])

    assert error.message =~ "Input tokens exceed the configured limit"
    assert error.details.code == "context_length_exceeded"
    assert error.details.error_type == "invalid_request_error"

    assert {:error, %BeamWeaver.Core.Error{type: :context_overflow}} = ChatModel.invoke(model, [Message.user("test")])

    assert {:ok, stream} = ChatModel.stream(context_overflow_model(), [Message.user("test")])

    assert [
             %BeamWeaver.Stream.Events.Error{
               error: %BeamWeaver.Core.Error{type: :context_overflow}
             }
           ] = Enum.to_list(stream)

    prompt_too_long = context_overflow_model("prompt is too long: 300000 tokens > 200000 maximum")

    assert {:error, %BeamWeaver.Core.Error{type: :context_overflow} = prompt_error} =
             CoreChatModel.invoke(prompt_too_long, [Message.user("test")])

    assert prompt_error.message =~ "prompt is too long"
  end

  test "replay matching catches tool and structured-output request shape regressions" do
    schema = %{
      type: "object",
      properties: %{city: %{type: "string"}, unit: %{type: "string"}},
      required: [:city]
    }

    request_body = %{
      "model" => "gpt-5.4-mini",
      "input" => [
        %{"type" => "message", "role" => "user", "content" => "weather in Paris"}
      ],
      "stream" => false,
      "tools" => [
        %{
          "type" => "function",
          "name" => "get_weather",
          "description" => "Get the current weather",
          "parameters" => %{
            "type" => "object",
            "properties" => %{
              "city" => %{"type" => "string"},
              "unit" => %{"type" => "string"}
            },
            "required" => ["city"]
          }
        }
      ],
      "text" => %{
        "format" => Messages.structured_output_format("WeatherAnswer", schema)
      }
    }

    response_body = %{
      "output" => [
        %{
          "type" => "message",
          "content" => [
            %{"type" => "output_text", "text" => ~s({"city":"Paris","unit":"c"})}
          ]
        }
      ]
    }

    cassette_path = write_gzip_cassette(request_body, BeamWeaver.JSON.encode!(response_body))
    model = replay_model(cassette_path)
    tool = weather_tool(schema)

    assert {:ok, response} =
             CoreChatModel.invoke(model, [Message.user("weather in Paris")],
               tools: [tool],
               response_format: %{name: "WeatherAnswer", schema: schema}
             )

    assert Message.text(response) == ~s({"city":"Paris","unit":"c"})
  end

  test "structured output stores parsed JSON and reports validator failures with response" do
    schema = %{
      type: "object",
      properties: %{response: %{type: "string"}},
      required: [:response]
    }

    request_body = %{
      "model" => "gpt-5.4-mini",
      "input" => [
        %{"type" => "message", "role" => "user", "content" => "respond with good"}
      ],
      "stream" => false,
      "text" => %{
        "format" => Messages.structured_output_format("BadModel", schema)
      }
    }

    response_body = %{
      "output" => [
        %{
          "type" => "message",
          "content" => [%{"type" => "output_text", "text" => ~s({"response":"good"})}]
        }
      ]
    }

    cassette_path =
      write_gzip_cassette([
        {request_body, response_body},
        {request_body, response_body},
        {request_body, response_body}
      ])

    model = replay_model(cassette_path)

    assert {:ok, response} =
             CoreChatModel.invoke(model, [Message.user("respond with good")],
               response_format: %{name: "BadModel", schema: schema}
             )

    assert response.metadata.parsed == %{"response" => "good"}

    validator = fn
      %{"response" => "bad"} -> :ok
      parsed -> {:error, {:unexpected_response, parsed}}
    end

    assert {:error, error} =
             CoreChatModel.invoke(model, [Message.user("respond with good")],
               response_format: %{name: "BadModel", schema: schema, validator: validator}
             )

    assert error.type == :structured_output_parse_error
    assert error.details.parsed == %{"response" => "good"}
    assert error.details.response.role == :assistant
    assert error.details.response.content_preview == ~s({"response":"good"})

    assert {:error, provider_error} =
             ChatModel.invoke(model, [Message.user("respond with good")],
               response_format: %{name: "BadModel", schema: schema, validator: validator}
             )

    assert provider_error.type == :structured_output_parse_error
    assert provider_error.details.parsed == %{"response" => "good"}
  end

  test "structured output preserves valid falsy parsed values" do
    schema = %{
      type: "object",
      properties: %{sandwiches: %{type: "array", items: %{type: "string"}}},
      required: [:sandwiches]
    }

    request_body = %{
      "model" => "gpt-5.4-mini",
      "input" => [%{"type" => "message", "role" => "user", "content" => "empty lunchbox"}],
      "stream" => false,
      "text" => %{
        "format" => Messages.structured_output_format("LunchBox", schema)
      }
    }

    response_body = %{
      "output" => [
        %{
          "type" => "message",
          "content" => [%{"type" => "output_text", "text" => ~s({"sandwiches":[]})}]
        }
      ]
    }

    model = replay_model(write_gzip_cassette(request_body, response_body))

    assert {:ok, response} =
             CoreChatModel.invoke(model, [Message.user("empty lunchbox")],
               response_format: %{name: "LunchBox", schema: schema}
             )

    assert response.metadata.parsed == %{"sandwiches" => []}
  end

  test "structured output refusal returns a tagged provider error" do
    schema = %{type: "object", properties: %{answer: %{type: "string"}}, required: [:answer]}

    request_body = %{
      "model" => "gpt-5.4-mini",
      "input" => [%{"type" => "message", "role" => "user", "content" => "refuse"}],
      "stream" => false,
      "text" => %{
        "format" => Messages.structured_output_format("Answer", schema)
      }
    }

    response_body = %{
      "output" => [
        %{
          "type" => "message",
          "content" => [%{"type" => "refusal", "refusal" => "I cannot comply."}]
        }
      ]
    }

    model = replay_model(write_gzip_cassette(request_body, response_body))

    assert {:error, %BeamWeaver.Core.Error{type: :openai_refusal} = error} =
             CoreChatModel.invoke(model, [Message.user("refuse")], response_format: %{name: "Answer", schema: schema})

    assert %{type: :refusal, refusal: "I cannot comply."} = error.details.refusal
    assert error.details.response.role == :assistant
    assert error.details.response.content_preview == ""
  end

  test "include_response_headers keeps public chat headers decoded" do
    request_body = %{
      "model" => "gpt-5.4-mini",
      "input" => [
        %{"type" => "message", "role" => "user", "content" => "headers"}
      ],
      "stream" => false
    }

    response_body = %{
      "output" => [
        %{
          "type" => "message",
          "content" => [%{"type" => "output_text", "text" => "header pong"}]
        }
      ]
    }

    cassette_path =
      write_gzip_cassette([
        {request_body, response_body,
         response_headers: [
           {"x-request-id", "req-openai-1"},
           {"openai-processing-ms", "17"},
           {"content-type", "application/json"}
         ]},
        {request_body, response_body,
         response_headers: [
           {"x-request-id", "req-openai-2"},
           {"openai-processing-ms", "19"},
           {"content-type", "application/json"}
         ]}
      ])

    model = %{replay_model(cassette_path) | include_response_headers: true}

    assert {:ok, response} = CoreChatModel.invoke(model, [Message.user("headers")])

    assert Message.text(response) == "header pong"
    assert response.metadata.headers == %{request_id: "req-openai-1", openai_processing_ms: "17"}
    assert response.metadata.request_id == "req-openai-1"
    refute Map.has_key?(response.metadata.headers, "content-type")

    assert {:ok, provider_response} = ChatModel.invoke(model, [Message.user("headers")])
    assert provider_response.metadata.headers == %{request_id: "req-openai-1", openai_processing_ms: "17"}
    assert provider_response.metadata.request_id == "req-openai-1"
  end

  test "audio input and output modality shape round-trips through replay" do
    request_body = %{
      "model" => "gpt-5.4",
      "input" => [
        %{
          "type" => "message",
          "role" => "user",
          "content" => [
            %{"type" => "input_text", "text" => "What is happening in this audio clip?"},
            %{"type" => "input_audio", "audio_url" => "data:audio/wav;base64,base64-audio"}
          ]
        }
      ],
      "stream" => false,
      "modalities" => ["text", "audio"],
      "audio" => %{"voice" => "alloy", "format" => "wav"}
    }

    response_body = %{
      "id" => "resp_audio",
      "output" => [
        %{
          "type" => "message",
          "id" => "msg_audio",
          "role" => "assistant",
          "content" => [
            %{"type" => "output_text", "text" => "Someone is speaking."},
            %{
              "type" => "output_audio",
              "audio" => %{
                "data" => "base64-output-audio",
                "format" => "wav",
                "transcript" => "Someone is speaking."
              }
            }
          ]
        }
      ]
    }

    cassette_path = write_gzip_cassette(request_body, BeamWeaver.JSON.encode!(response_body))
    model = replay_model(cassette_path)

    assert {:ok, response} =
             CoreChatModel.invoke(
               model,
               [
                 Message.user([
                   %{"type" => "text", "text" => "What is happening in this audio clip?"},
                   %{"type" => "audio", "base64" => "base64-audio", "mime_type" => "audio/wav"}
                 ])
               ],
               model: "gpt-5.4",
               modalities: ["text", "audio"],
               audio: %{voice: "alloy", format: "wav"}
             )

    assert Message.text(response) == "Someone is speaking."

    assert [
             %{type: :text, text: "Someone is speaking."},
             %{
               type: :audio,
               audio: %{
                 "data" => "base64-output-audio",
                 "format" => "wav",
                 "transcript" => "Someone is speaking."
               }
             }
           ] = response.content

    assert %{"audio" => %{"data" => "base64-output-audio"}} = response.metadata.audio
  end

  test "Responses API option surface preserves provider request controls" do
    request_body = %{
      "model" => "gpt-5.5",
      "input" => [
        %{"type" => "message", "role" => "user", "content" => "option check"}
      ],
      "stream" => false,
      "custom_non_openai_param" => "kept",
      "text" => %{"verbosity" => "high"},
      "reasoning" => %{"effort" => "none"},
      "temperature" => 0.4,
      "max_output_tokens" => 100,
      "top_p" => 0.9,
      "frequency_penalty" => 0.1,
      "presence_penalty" => 0.2,
      "seed" => 42,
      "parallel_tool_calls" => true,
      "metadata" => %{"trace_id" => "trace_123"},
      "user" => "user_123",
      "service_tier" => "auto",
      "store" => false
    }

    response_body = %{
      "output" => [
        %{
          "type" => "message",
          "content" => [%{"type" => "output_text", "text" => "options accepted"}]
        }
      ]
    }

    cassette_path = write_gzip_cassette(request_body, BeamWeaver.JSON.encode!(response_body))
    model = replay_model(cassette_path)

    assert {:ok, response} =
             CoreChatModel.invoke(model, [Message.user("option check")],
               model: "gpt-5.5",
               extra_body: %{custom_non_openai_param: "kept"},
               verbosity: :high,
               reasoning_effort: :none,
               temperature: 0.4,
               max_tokens: 100,
               top_p: 0.9,
               frequency_penalty: 0.1,
               presence_penalty: 0.2,
               seed: 42,
               parallel_tool_calls: true,
               metadata: %{trace_id: "trace_123"},
               user: "user_123",
               service_tier: :auto,
               store: false
             )

    assert Message.text(response) == "options accepted"
  end

  test "Responses API serializes OpenAI Fast mode" do
    model = ChatModel.new(model: "gpt-5.6-sol")

    assert {:ok, body} =
             ChatModel.request_body(model, [Message.user("fast option check")], service_tier: :fast)

    assert body["service_tier"] == "fast"
  end

  test "known OpenAI profiles reject fields outside the current Responses schema" do
    model = ChatModel.new(model: "gpt-5.4")

    for {param, value} <- [
          audio: %{voice: "alloy"},
          frequency_penalty: 0.2,
          modalities: ["text"],
          seed: 42
        ] do
      assert {:error, error} =
               ChatModel.request_body(model, [Message.user("invalid")], [{param, value}])

      assert error.type == :unsupported_model_param
      assert error.details.params == [param]
    end
  end

  test "Responses request builder applies store false replay sanitization before extra body merge" do
    model = ChatModel.new(model: "gpt-5.5")

    messages = [
      Message.assistant([
        %{type: :text, id: "msg_cached", text: "cached"},
        %{type: :reasoning, id: "rs_cached", encrypted_content: "encrypted", summary: []}
      ])
    ]

    assert {:ok, body} =
             ChatModel.request_body(model, messages, extra_body: %{store: false, custom_non_openai_param: "kept"})

    assert body["store"] == false
    assert body["custom_non_openai_param"] == "kept"

    assert [
             %{
               "type" => "message",
               "role" => "assistant",
               "content" => [%{"type" => "output_text", "text" => "cached"}]
             },
             %{"type" => "reasoning", "encrypted_content" => "encrypted"}
           ] = body["input"]

    encoded = BeamWeaver.JSON.encode!(body["input"])
    refute encoded =~ "msg_cached"
    refute encoded =~ "rs_cached"
  end

  test "profile param policy rejects unsupported request params before transport" do
    profile =
      Profile.new(%{
        provider: :openai,
        id: "strict-model",
        supported_params: [:max_output_tokens]
      })

    model = %ChatModel{
      model: "strict-model",
      profile: profile,
      param_policy: %ParamPolicy{mode: :strict}
    }

    assert {:error, error} =
             ChatModel.request_body(model, [Message.user("hello")], temperature: 0.3)

    assert error.type == :unsupported_model_param
    assert error.details.params == [:temperature]
  end

  test "warn param policy emits telemetry and still builds provider request body" do
    profile =
      Profile.new(%{
        provider: :openai,
        id: "warn-model",
        supported_params: [:max_output_tokens]
      })

    handler_id = "openai-param-warning-#{System.unique_integer([:positive])}"

    :telemetry.attach(
      handler_id,
      [:beam_weaver, :models, :param_warning],
      &__MODULE__.handle_param_warning/4,
      self()
    )

    try do
      assert {:ok, body} =
               ChatModel.request_body(
                 %ChatModel{model: "warn-model", profile: profile},
                 [Message.user("hello")],
                 temperature: 0.3,
                 param_policy: :warn
               )

      assert body["temperature"] == 0.3

      assert_received {:param_warning, [:beam_weaver, :models, :param_warning], %{count: 1},
                       %{provider: :openai, model: "warn-model", params: [:temperature]}}
    after
      :telemetry.detach(handler_id)
    end
  end

  test "unknown profiles are permissive by default while escape hatches stay explicit" do
    unknown = Profile.new(provider: :openai, id: "future-model", extra: %{unknown: true})

    assert {:ok, body} =
             ChatModel.request_body(
               %ChatModel{model: "future-model", profile: unknown},
               [Message.user("hello")],
               temperature: 0.3,
               extra_body: %{custom_vendor_param: true, another_vendor_param: "ok"},
               provider_opts: %{trace: true}
             )

    assert body["temperature"] == 0.3
    assert body["custom_vendor_param"] == true
    assert body["another_vendor_param"] == "ok"
  end

  test "GPT-5 request builder drops unsupported temperature unless reasoning effort is none" do
    for model <- ["GPT-5-NANO", "GPT-5-2025-01-01", "Gpt-5-Turbo", "gPt-5-mini"] do
      assert {:ok, restricted} =
               ChatModel.request_body(
                 %ChatModel{model: model, temperature: 0.5},
                 [Message.user("hello")]
               )

      refute Map.has_key?(restricted, "temperature")
    end

    assert {:ok, allowed} =
             ChatModel.request_body(
               %ChatModel{model: "gpt-5.5", temperature: 0.5, reasoning_effort: :none},
               [Message.user("hello")]
             )

    assert allowed["temperature"] == 0.5
    assert allowed["reasoning"] == %{"effort" => "none"}

    assert {:error, %{type: :deprecated_model}} =
             ChatModel.request_body(
               %ChatModel{model: "gpt-5-chat", temperature: 0.7},
               [Message.user("hello")]
             )
  end

  test "GPT-5.6 request builder passes max effort, pro mode, and persisted reasoning context" do
    assert {:ok, body} =
             ChatModel.request_body(
               ChatModel.new(model: "gpt-5.6-sol"),
               [Message.user("solve this")],
               reasoning: %{effort: :max, mode: :pro, context: :all_turns}
             )

    assert body["reasoning"] == %{
             "effort" => "max",
             "mode" => "pro",
             "context" => "all_turns"
           }
  end

  test "image-only models resolve in the registry and are rejected by the Responses adapter" do
    messages = [Message.user("draw a square")]
    model = Models.init_chat_model!("openai:gpt-image-2.6-flare")
    assert model.profile.image_outputs

    assert {:error, %{details: %{alternative_api: :images}}} = ChatModel.request_body(model, messages)

    assert {:error, %{details: %{alternative_api: :images}}} =
             ChatModel.request_body(ChatModel.new(), messages, model: "gpt-image-2.6-sunburst")
  end

  test "per-call model overrides validate against the selected OpenAI model's profile" do
    messages = [Message.user("hello")]
    options = [model: "gpt-6.1-terra", reasoning_effort: :none, temperature: 0.3]
    responses = ChatModel.new(model: "gpt-6.1-sol")
    completions = BeamWeaver.OpenAI.ChatCompletionsModel.new(model: "gpt-6.1-sol")

    assert {:ok, %{"model" => "gpt-6.1-terra", "temperature" => 0.3}} =
             ChatModel.request_body(responses, messages, options)

    assert {:ok, %{"model" => "gpt-6.1-terra", "temperature" => 0.3}} =
             BeamWeaver.OpenAI.ChatCompletionsModel.request_body(completions, messages, options)
  end

  test "GPT-6-Cyber resolves through the Responses adapter with Daybreak options" do
    model = Models.init_chat_model!("openai:gpt-6-cyber", access_programs: %{cyber: "daybreak_red"})

    assert {:ok, body} =
             ChatModel.request_body(model, [Message.user("verify a regression test")], safety_identifier: "test-user")

    assert body["model"] == "gpt-6-cyber"
    assert body["access_programs"] == %{"cyber" => "daybreak_red"}
    assert body["safety_identifier"] == "test-user"
  end

  test "deprecated Daybreak models are absent from the catalog and rejected before dispatch" do
    catalog = Enum.map(Models.ProfileRegistry.profiles(:openai), & &1.id)

    for id <- ~w(gpt-daybreak-blue-latest gpt-daybreak-red-latest gpt-5.5-cyber-preview) do
      refute id in catalog
      assert {:error, %{type: :deprecated_model}} = Models.ProfileRegistry.fetch(:openai, id)

      for api <- [:responses, :chat_completions] do
        assert {:error, %{type: :deprecated_model}} = Models.init_chat_model("openai:" <> id, api: api)
        model = Models.init_chat_model!("openai:gpt-6.2-sol", api: api)

        for opts <- [[model: id], [extra_body: %{"model" => id}]] do
          assert {:error, %{type: :deprecated_model}} = CoreChatModel.invoke(model, "Hello", opts)
        end
      end
    end
  end

  test "supported named Daybreak models pass the selected program on Responses" do
    for {program, ids} <- [
          daybreak_blue: ~w(gpt-5.6-sol gpt-5.6-terra gpt-5.6-luna gpt-6-sol gpt-6-luna gpt-6-astra gpt-6.1-sol
        gpt-6.1-terra gpt-6.2-astra gpt-6.2-sol),
          daybreak_red: ~w(gpt-5.6-cyber gpt-6-cyber)
        ],
        id <- ids do
      model = Models.init_chat_model!("openai:" <> id)
      assert model.profile.extra.access_program == program
      assert {:ok, body} = ChatModel.request_body(model, [Message.user("Hello")], access_programs: %{cyber: program})
      assert body["access_programs"] == %{"cyber" => Atom.to_string(program)}
      assert body["model"] == id
    end
  end

  test "Chat Completions rejects an explicit access program instead of silently omitting it" do
    model = Models.init_chat_model!("openai:gpt-5.6-sol", api: :chat_completions)

    for opts <- [[access_programs: %{cyber: :standard}], [extra_body: %{"access_programs" => %{}}]] do
      assert {:error, %{type: :unsupported_model_param, details: %{alternative_api: :responses}}} =
               CoreChatModel.invoke(model, "Hello", opts)
    end
  end

  test "Daybreak replies preserve the served model and effective program for cost reconciliation" do
    model =
      Models.init_chat_model!("openai:gpt-6-cyber",
        api_key: "test",
        transport: BeamWeaver.TestSupport.Conformance.Fakes.Transport
      )

    result = %{
      "id" => "resp_fixture",
      "model" => "gpt-6-cyber",
      "status" => "completed",
      "access_programs" => %{"cyber" => "daybreak_red"},
      "output_text" => "OK",
      "usage" => %{"input_tokens" => 1000, "output_tokens" => 10, "total_tokens" => 1010}
    }

    assert {:ok, reply} = CoreChatModel.invoke(model, "Hello", transport_opts: [body: result])
    assert reply.response_metadata.model.requested_model == "gpt-6-cyber"
    assert reply.response_metadata.access_programs == result["access_programs"]
    assert {:ok, served} = Models.ProfileRegistry.fetch(:openai, reply.response_metadata.model.model)
    assert_in_delta Models.UsageCost.calculate(served, reply.usage_metadata).total_cost, 0.021, 1.0e-12
  end

  test "reasoning-required GPT-6 models enforce Responses parameter constraints" do
    for model_id <- ["gpt-6-astra", "gpt-6.1-sol", "gpt-6.2-astra", "gpt-6.2-sol"] do
      model = ChatModel.new(model: model_id)

      assert {:ok, body} =
               ChatModel.request_body(model, [Message.user("solve this")],
                 reasoning: %{effort: :max, mode: :pro},
                 max_tokens: 4_096,
                 prompt_cache_options: %{mode: :explicit, ttl: "30m"}
               )

      assert body["model"] == model_id
      assert body["reasoning"] == %{"effort" => "max", "mode" => "pro"}
      assert body["max_output_tokens"] == 4_096
      assert body["prompt_cache_options"] == %{"mode" => "explicit", "ttl" => "30m"}

      for {param, value} <- [
            temperature: 0.2,
            top_p: 0.8,
            top_logprobs: 2,
            modalities: ["audio"]
          ] do
        assert {:error, error} =
                 ChatModel.request_body(model, [Message.user("invalid")], [{param, value}])

        assert error.type == :unsupported_model_param
        assert error.details.params == [param]
      end

      for effort <- [:none, :minimal] do
        assert {:error, error} =
                 ChatModel.request_body(model, [Message.user("invalid")], reasoning_effort: effort)

        assert error.type == :invalid_model_option
        assert error.details.reasoning_effort == to_string(effort)
      end

      assert {:error, include_error} =
               ChatModel.request_body(model, [Message.user("invalid")], include: ["message.output_text.logprobs"])

      assert include_error.type == :invalid_model_option
    end
  end

  test "GPT-6.2 Responses keep reusable instructions in the developer prefix" do
    model = Models.init_chat_model!("openai:gpt-6.2-sol")
    messages = [Message.system("stable policy"), Message.user("question")]

    assert {:ok, body} =
             ChatModel.request_body(model, messages,
               instructions: "turn-only guidance",
               background: true,
               background_options: %{completion_window: "2h", continuation_id: "run-42"},
               service_tier: :default
             )

    assert [%{"role" => "developer", "content" => "stable policy"}, %{"role" => "user"}] = body["input"]
    assert body["instructions"] == "turn-only guidance"
    assert body["background"] == true
    assert body["background_options"] == %{"completion_window" => "2h", "continuation_id" => "run-42"}
    assert body["service_tier"] == "default"

    assert {:ok, %{"input" => [%{"role" => "system"} | _]}} =
             ChatModel.request_body(model, messages, model: "gpt-6.1-sol")
  end

  test "GPT-6.2 rejects Flex on both endpoints and native tools on Chat Completions" do
    completions = BeamWeaver.OpenAI.ChatCompletionsModel
    messages = [Message.user("Hello")]

    for id <- ["gpt-6.2-astra", "gpt-6.2-sol"] do
      for adapter <- [ChatModel, completions] do
        assert {:error, %{details: %{service_tier: "flex"}}} =
                 adapter.request_body(adapter.new(model: id), messages, service_tier: :flex)
      end

      model = completions.new(model: id)

      assert {:ok, %{"max_completion_tokens" => 256}} =
               completions.request_body(model, messages, max_tokens: 256)

      assert {:error, %{details: %{alternative_api: :responses}}} =
               completions.request_body(model, messages, tools: [%{"type" => "web_search"}])
    end
  end

  test "GPT-6.2 Astra for Law resolves as a Trusted Access Responses configuration" do
    id = "gpt-6.2-astra-law"
    model = Models.init_chat_model!("openai:#{id}")
    messages = [Message.system("stable policy"), Message.user("question")]

    assert model.profile.extra.availability == :trusted_access

    assert {:ok, %{"model" => ^id, "input" => [%{"role" => "developer"} | _]}} =
             ChatModel.request_body(model, messages)

    completions = BeamWeaver.OpenAI.ChatCompletionsModel.new(model: id)

    assert {:error, %{details: %{alternative_api: :responses}}} =
             BeamWeaver.OpenAI.ChatCompletionsModel.request_body(completions, messages)
  end

  test "reasoning-required Responses requests combine tools with structured output" do
    assert {:ok, %ChatModel{} = model} = Models.init_chat_model("openai:gpt-6.1-sol")
    assert {:ok, body} = ChatModel.request_body(model, [Message.user("use the tools")])
    assert body["model"] == "gpt-6.1-sol"
    refute Map.has_key?(body, "reasoning")

    for effort <- [:low, :medium, :high, :xhigh, :max] do
      assert {:ok, body} =
               ChatModel.request_body(model, [Message.user("solve")],
                 reasoning_effort: effort,
                 tools: [%{"type" => "web_search"}],
                 response_format: %{
                   name: "Answer",
                   schema: %{type: "object", properties: %{answer: %{type: "string"}}, required: ["answer"]}
                 }
               )

      assert body["reasoning"] == %{"effort" => to_string(effort)}
      assert body["tools"] == [%{"type" => "web_search"}]
      assert body["text"]["format"]["type"] == "json_schema"
    end
  end

  test "optional-reasoning models validate Responses request controls" do
    for model_id <- ["gpt-6-sol", "gpt-6-luna"] do
      assert {:ok, %ChatModel{} = model} = Models.init_chat_model("openai:#{model_id}")

      assert {:ok, body} =
               ChatModel.request_body(model, [Message.user("solve")],
                 reasoning: %{effort: :high},
                 max_tokens: 1_024
               )

      assert body["model"] == model_id
      assert body["reasoning"] == %{"effort" => "high"}
      assert body["max_output_tokens"] == 1_024

      assert {:ok, no_reasoning_body} =
               ChatModel.request_body(model, [Message.user("answer")],
                 reasoning_effort: :none,
                 temperature: 0.4
               )

      assert no_reasoning_body["temperature"] == 0.4

      assert {:error, effort_error} =
               ChatModel.request_body(model, [Message.user("invalid")], reasoning_effort: :minimal)

      assert effort_error.type == :invalid_model_option

      assert {:error, sampling_error} =
               ChatModel.request_body(model, [Message.user("invalid")], top_p: 0.8)

      assert sampling_error.details.params == [:top_p]
    end
  end

  test "GPT-6 request builder treats a nil reasoning effort as unset" do
    model = ChatModel.new(model: "gpt-6-sol")

    for reasoning <- [%{effort: nil}, %{"effort" => nil}] do
      assert {:ok, body} = ChatModel.request_body(model, [Message.user("hi")], reasoning: reasoning)
      refute Map.has_key?(body, "reasoning")
    end

    assert {:ok, body} = ChatModel.request_body(model, [Message.user("hi")], reasoning: %{effort: nil, summary: :auto})
    assert body["reasoning"] == %{"summary" => "auto"}

    assert {:ok, body} =
             ChatModel.request_body(model, [Message.user("hi")], reasoning: %{effort: nil}, reasoning_effort: :low)

    assert body["reasoning"] == %{"effort" => "low"}
  end

  test "Responses carries access programs and prompt-cache prewarming from the current schema" do
    model = ChatModel.new(model: "gpt-6-sol")

    assert {:ok, body} =
             ChatModel.request_body(model, [Message.user("warm this prompt")],
               access_programs: %{cyber: :standard},
               prompt_cache_options: %{mode: :explicit, ttl: "30m", prewarm: true}
             )

    assert body["access_programs"] == %{"cyber" => "standard"}

    assert body["prompt_cache_options"] == %{
             "mode" => "explicit",
             "ttl" => "30m",
             "prewarm" => true
           }
  end

  test "structured output verbosity is merged into the Responses API text options" do
    schema = %{
      type: "object",
      properties: %{answer: %{type: "string"}},
      required: [:answer]
    }

    assert {:ok, body} =
             ChatModel.request_body(
               %ChatModel{model: "gpt-5.4-mini", verbosity: :high},
               [
                 Message.user("hello")
               ],
               response_format: %{name: "Answer", schema: schema}
             )

    assert body["text"]["verbosity"] == "high"
    assert body["text"]["format"]["type"] == "json_schema"
    assert body["text"]["format"]["schema"]["properties"]["answer"]["type"] == "string"
  end

  test "streams Responses API text deltas from a replay cassette" do
    request_body = %{
      "model" => "gpt-5.4-mini",
      "input" => [
        %{"type" => "message", "role" => "user", "content" => "tell a tiny story"}
      ],
      "stream" => true
    }

    response_body = """
    event: response.output_text.delta
    data: {"type":"response.output_text.delta","delta":"Once"}

    event: response.output_text.delta
    data: {"type":"response.output_text.delta","delta":" upon"}

    event: response.output_text.delta
    data: {"type":"response.output_text.delta","delta":" a time"}

    data: [DONE]
    """

    cassette_path =
      write_gzip_cassette(request_body, response_body, content_type: "text/event-stream")

    model = replay_model(cassette_path)

    assert {:ok, chunks} = ChatModel.stream(model, [Message.user("tell a tiny story")])
    assert Enum.to_list(chunks) == ["Once", " upon", " a time"]
  end

  test "streams Responses API lifecycle events" do
    request_body = %{
      "model" => "gpt-5.4-mini",
      "input" => [
        %{"type" => "message", "role" => "user", "content" => "tell a tiny story"}
      ],
      "stream" => true,
      "metadata" => %{"trace_id" => "responses-meta"}
    }

    response_body = """
    event: response.output_text.delta
    data: {"type":"response.output_text.delta","item_id":"msg_1","delta":"Once"}

    event: response.completed
    data: {"type":"response.completed","response":{"id":"resp_stream","usage":{"total_tokens":5}}}
    """

    cassette_path =
      write_gzip_cassette(request_body, response_body, content_type: "text/event-stream")

    model = replay_model(cassette_path)

    assert {:ok, events} =
             ChatModel.stream_events(model, [Message.user("tell a tiny story")],
               metadata: %{trace_id: "responses-meta"}
             )

    assert Enum.any?(
             events,
             &match?(
               %{
                 "event" => "content-block-delta",
                 "delta" => %{"type" => "text-delta", "text" => "Once"}
               },
               &1
             )
           )

    assert Enum.any?(events, &match?(%{"event" => "message-finish"}, &1))
  end

  test "reconstructs streamed Responses API tool calls into an assistant message" do
    schema = %{
      "type" => "object",
      "properties" => %{"city" => %{"type" => "string"}},
      "required" => ["city"]
    }

    request_body = %{
      "model" => "gpt-5.4-mini",
      "input" => [
        %{"type" => "message", "role" => "user", "content" => "weather in San Francisco"}
      ],
      "stream" => true,
      "tools" => [
        %{
          "type" => "function",
          "name" => "get_weather",
          "description" => "Get the current weather",
          "parameters" => schema
        }
      ]
    }

    response_body = """
    event: response.created
    data: {"type":"response.created","response":{"id":"resp_stream_tool","model":"gpt-5.4-mini","output":[]}}

    event: response.output_item.added
    data: {"type":"response.output_item.added","output_index":0,"item":{"type":"function_call","id":"fc_1","call_id":"call_1","name":"get_weather","namespace":"weather","arguments":""}}

    event: response.function_call_arguments.delta
    data: {"type":"response.function_call_arguments.delta","output_index":0,"item_id":"fc_1","delta":"{\\\"city\\\":"}

    event: response.function_call_arguments.delta
    data: {"type":"response.function_call_arguments.delta","output_index":0,"item_id":"fc_1","delta":"\\\"San Francisco\\\"}"}

    event: response.function_call_arguments.done
    data: {"type":"response.function_call_arguments.done","output_index":0,"item_id":"fc_1","name":"get_weather","arguments":"{\\\"city\\\":\\\"San Francisco\\\"}"}

    event: response.completed
    data: {"type":"response.completed","response":{"id":"resp_stream_tool","model":"gpt-5.4-mini","usage":{"total_tokens":32},"output":[]}}

    data: [DONE]
    """

    cassette_path =
      write_gzip_cassette(request_body, response_body, content_type: "text/event-stream")

    model = replay_model(cassette_path)
    tool = weather_tool(schema)

    assert {:ok, response} =
             ChatModel.stream_response(model, [Message.user("weather in San Francisco")], tools: [tool])

    assert [
             %ToolCall{
               id: "call_1",
               provider_id: "fc_1",
               call_id: "call_1",
               name: "get_weather",
               args: %{"city" => "San Francisco"}
             }
           ] = response.tool_calls

    assert [
             %{
               "type" => "function_call",
               "namespace" => "weather",
               "arguments" => ~s({"city":"San Francisco"})
             }
           ] = response.metadata.output
  end

  test "streamed image generation requests and preserves partial image frames" do
    image_tool = ToolCalling.image_generation(quality: "low", output_format: "jpeg")

    request_body = %{
      "model" => "gpt-5.4-mini",
      "input" => [
        %{"type" => "message", "role" => "user", "content" => "draw a tiny green word"}
      ],
      "stream" => true,
      "tools" => [
        %{
          "type" => "image_generation",
          "quality" => "low",
          "output_format" => "jpeg",
          "partial_images" => 1
        }
      ]
    }

    response_body = """
    event: response.created
    data: {"type":"response.created","response":{"id":"resp_img_stream","model":"gpt-5.4-mini","output":[]}}

    event: response.output_item.added
    data: {"type":"response.output_item.added","output_index":0,"item":{"type":"image_generation_call","id":"ig_1","status":"in_progress"}}

    event: response.image_generation_call.partial_image
    data: {"type":"response.image_generation_call.partial_image","output_index":0,"item_id":"ig_1","partial_image_index":0,"partial_image_b64":"first-frame"}

    event: response.output_item.done
    data: {"type":"response.output_item.done","output_index":0,"item":{"type":"image_generation_call","id":"ig_1","status":"completed","result":"final-image","output_format":"jpeg"}}

    event: response.completed
    data: {"type":"response.completed","response":{"id":"resp_img_stream","model":"gpt-5.4-mini","output":[]}}

    data: [DONE]
    """

    cassette_path =
      write_gzip_cassette(request_body, response_body, content_type: "text/event-stream")

    model = replay_model(cassette_path)

    assert {:ok, response} =
             ChatModel.stream_response(model, [Message.user("draw a tiny green word")], tools: [image_tool])

    assert %{
             "type" => "image_generation_call",
             "id" => "ig_1",
             "status" => "completed",
             "result" => "final-image",
             "partial_images" => [
               %{"partial_image_index" => 0, "partial_image_b64" => "first-frame"}
             ]
           } = Responses.first_output_item(response, "image_generation_call")
  end

  test "streams content-block lifecycle events from a replay cassette" do
    request_body = %{
      "model" => "gpt-5.4-mini",
      "input" => [
        %{"type" => "message", "role" => "user", "content" => "think then answer"}
      ],
      "stream" => true
    }

    response_body = """
    event: response.created
    data: {"type":"response.created","response":{"id":"resp_events","model":"gpt-5.4-mini","output":[]}}

    event: response.output_item.added
    data: {"type":"response.output_item.added","output_index":0,"item":{"type":"reasoning","id":"rs_1","summary":[]}}

    event: response.reasoning_summary_part.added
    data: {"type":"response.reasoning_summary_part.added","output_index":0,"item_id":"rs_1","summary_index":0,"part":{"type":"summary_text","text":""}}

    event: response.reasoning_summary_text.delta
    data: {"type":"response.reasoning_summary_text.delta","output_index":0,"item_id":"rs_1","summary_index":0,"delta":"checked"}

    event: response.reasoning_summary_text.done
    data: {"type":"response.reasoning_summary_text.done","output_index":0,"item_id":"rs_1","summary_index":0,"text":"checked"}

    event: response.output_item.added
    data: {"type":"response.output_item.added","output_index":1,"item":{"type":"message","id":"msg_1","role":"assistant","content":[]}}

    event: response.content_part.added
    data: {"type":"response.content_part.added","output_index":1,"item_id":"msg_1","content_index":0,"part":{"type":"output_text","text":""}}

    event: response.output_text.delta
    data: {"type":"response.output_text.delta","output_index":1,"item_id":"msg_1","content_index":0,"delta":"done"}

    event: response.output_text.done
    data: {"type":"response.output_text.done","output_index":1,"item_id":"msg_1","content_index":0,"text":"done"}

    event: response.completed
    data: {"type":"response.completed","response":{"id":"resp_events","model":"gpt-5.4-mini","usage":{"total_tokens":10},"output":[]}}

    data: [DONE]
    """

    cassette_path =
      write_gzip_cassette(request_body, response_body, content_type: "text/event-stream")

    model = replay_model(cassette_path)

    assert {:ok, events} = ChatModel.stream_events(model, [Message.user("think then answer")])
    events = Enum.to_list(events)

    assert [
             %{"event" => "message-start", "message" => %{"id" => "resp_events"}},
             %{"event" => "content-block-start", "index" => 0},
             %{
               "event" => "content-block-delta",
               "index" => 0,
               "delta" => %{"type" => "reasoning-delta", "reasoning" => "checked"}
             },
             %{
               "event" => "content-block-finish",
               "index" => 0,
               "content" => %{"type" => "reasoning", "reasoning" => "checked"}
             },
             %{"event" => "content-block-start", "index" => 1},
             %{
               "event" => "content-block-delta",
               "index" => 1,
               "delta" => %{"type" => "text-delta", "text" => "done"}
             },
             %{
               "event" => "content-block-finish",
               "index" => 1,
               "content" => %{"type" => "text", "text" => "done"}
             },
             %{
               "event" => "message-finish",
               "message" => %{"id" => "resp_events", "usage" => %{"total_tokens" => 10}}
             }
           ] = events
  end

  test "stream, stream_response, and stream_events reconstruct streamed Responses output" do
    request_body = %{
      "model" => "gpt-5.4-mini",
      "input" => [
        %{"type" => "message", "role" => "user", "content" => "async stream"}
      ],
      "stream" => true
    }

    response_body = """
    event: response.created
    data: {"type":"response.created","response":{"id":"resp_async_stream","model":"gpt-5.4-mini","output":[]}}

    event: response.output_item.added
    data: {"type":"response.output_item.added","output_index":0,"item":{"type":"message","id":"msg_async","role":"assistant","content":[]}}

    event: response.content_part.added
    data: {"type":"response.content_part.added","output_index":0,"item_id":"msg_async","content_index":0,"part":{"type":"output_text","text":""}}

    event: response.output_text.delta
    data: {"type":"response.output_text.delta","output_index":0,"item_id":"msg_async","content_index":0,"delta":"async "}

    event: response.output_text.delta
    data: {"type":"response.output_text.delta","output_index":0,"item_id":"msg_async","content_index":0,"delta":"done"}

    event: response.output_text.done
    data: {"type":"response.output_text.done","output_index":0,"item_id":"msg_async","content_index":0,"text":"async done"}

    event: response.output_item.done
    data: {"type":"response.output_item.done","output_index":0,"item":{"type":"message","id":"msg_async","role":"assistant","status":"completed","content":[{"type":"output_text","text":"async done"}]}}

    event: response.completed
    data: {"type":"response.completed","response":{"id":"resp_async_stream","model":"gpt-5.4-mini","usage":{"total_tokens":9},"output":[]}}

    data: [DONE]
    """

    model =
      replay_model(write_gzip_cassette(request_body, response_body, content_type: "text/event-stream"))

    assert {:ok, stream} = ChatModel.stream(model, [Message.user("async stream")])
    assert Enum.to_list(stream) == ["async ", "done"]

    assert {:ok, response} = ChatModel.stream_response(model, [Message.user("async stream")])
    assert Message.text(response) == "async done"
    assert response.metadata.usage == %{"total_tokens" => 9}

    assert {:ok, events} = ChatModel.stream_events(model, [Message.user("async stream")])

    assert Enum.any?(
             events,
             &match?(
               %{
                 "event" => "content-block-finish",
                 "content" => %{"type" => "text", "text" => "async done"}
               },
               &1
             )
           )
  end

  test "streams function-call lifecycle events from a replay cassette" do
    schema = %{
      "type" => "object",
      "properties" => %{"city" => %{"type" => "string"}},
      "required" => ["city"]
    }

    request_body = %{
      "model" => "gpt-5.4-mini",
      "input" => [
        %{"type" => "message", "role" => "user", "content" => "weather in San Francisco"}
      ],
      "stream" => true,
      "tools" => [
        %{
          "type" => "function",
          "name" => "get_weather",
          "description" => "Get the current weather",
          "parameters" => schema
        }
      ]
    }

    response_body = """
    event: response.created
    data: {"type":"response.created","response":{"id":"resp_tool_events","model":"gpt-5.4-mini","output":[]}}

    event: response.output_item.added
    data: {"type":"response.output_item.added","output_index":0,"item":{"type":"function_call","id":"fc_1","call_id":"call_1","name":"get_weather","arguments":""}}

    event: response.function_call_arguments.delta
    data: {"type":"response.function_call_arguments.delta","output_index":0,"item_id":"fc_1","delta":"{\\\"city\\\":"}

    event: response.function_call_arguments.delta
    data: {"type":"response.function_call_arguments.delta","output_index":0,"item_id":"fc_1","delta":"\\\"San Francisco\\\"}"}

    event: response.function_call_arguments.done
    data: {"type":"response.function_call_arguments.done","output_index":0,"item_id":"fc_1","name":"get_weather","arguments":"{\\\"city\\\":\\\"San Francisco\\\"}"}

    event: response.output_item.done
    data: {"type":"response.output_item.done","output_index":0,"item":{"type":"function_call","id":"fc_1","call_id":"call_1","name":"get_weather","arguments":"{\\\"city\\\":\\\"San Francisco\\\"}","status":"completed"}}

    event: response.completed
    data: {"type":"response.completed","response":{"id":"resp_tool_events","model":"gpt-5.4-mini","usage":{"total_tokens":18},"output":[]}}

    data: [DONE]
    """

    cassette_path =
      write_gzip_cassette(request_body, response_body, content_type: "text/event-stream")

    model = replay_model(cassette_path)
    tool = weather_tool(schema)

    assert {:ok, events} =
             ChatModel.stream_events(model, [Message.user("weather in San Francisco")], tools: [tool])

    events = Enum.to_list(events)

    assert [
             %{"event" => "message-start", "message" => %{"id" => "resp_tool_events"}},
             %{
               "event" => "content-block-start",
               "index" => 0,
               "content" => %{"type" => "tool_call_chunk", "id" => "call_1"}
             },
             %{
               "event" => "content-block-delta",
               "index" => 0,
               "delta" => %{
                 "type" => "block-delta",
                 "fields" => %{"type" => "tool_call_chunk", "args" => ~s({"city":)}
               }
             },
             %{
               "event" => "content-block-delta",
               "index" => 0,
               "delta" => %{
                 "type" => "block-delta",
                 "fields" => %{"type" => "tool_call_chunk", "args" => ~s("San Francisco"})}
               }
             },
             %{
               "event" => "content-block-finish",
               "index" => 0,
               "content" => %{
                 "type" => "tool_call",
                 "id" => "call_1",
                 "name" => "get_weather",
                 "args" => %{"city" => "San Francisco"}
               }
             },
             %{
               "event" => "message-finish",
               "message" => %{"id" => "resp_tool_events", "usage" => %{"total_tokens" => 18}}
             }
           ] = events
  end

  test "batch preserves input order while matching each replay request body" do
    interactions = [
      {
        %{
          "model" => "gpt-5.4-mini",
          "input" => [%{"type" => "message", "role" => "user", "content" => "first"}],
          "stream" => false
        },
        %{
          "output" => [
            %{
              "type" => "message",
              "content" => [%{"type" => "output_text", "text" => "first response"}]
            }
          ]
        }
      },
      {
        %{
          "model" => "gpt-5.4-mini",
          "input" => [%{"type" => "message", "role" => "user", "content" => "second"}],
          "stream" => false
        },
        %{
          "output" => [
            %{
              "type" => "message",
              "content" => [%{"type" => "output_text", "text" => "second response"}]
            }
          ]
        }
      }
    ]

    model = replay_model(write_gzip_cassette(interactions))

    assert [{:ok, first}, {:ok, second}] =
             CoreChatModel.batch(model, [[Message.user("first")], [Message.user("second")]])

    assert Message.text(first) == "first response"
    assert Message.text(second) == "second response"
  end

  defp replay_model(cassette_path) do
    %ChatModel{
      model: "gpt-5.4-mini",
      api_key: "sk-replay-test",
      transport: BeamWeaver.Transport.Replay,
      transport_opts: [cassette_path: cassette_path]
    }
  end

  defp context_overflow_model(message \\ nil) do
    %ChatModel{
      model: "gpt-5.4-mini",
      api_key: "sk-fake-test",
      transport: BeamWeaver.TestSupport.Conformance.Fakes.Transport,
      transport_opts: [
        status: 400,
        body: context_overflow_body(message),
        expect: %{method: :post, path: "/responses"}
      ]
    }
  end

  defp context_overflow_body(message) do
    message =
      message ||
        "Input tokens exceed the configured limit of 272000 tokens. Your messages resulted in 300007 tokens. Please reduce the length of the messages."

    %{
      "error" => %{
        "message" => message,
        "type" => "invalid_request_error",
        "param" => "messages",
        "code" =>
          if(String.contains?(message, "prompt is too long"),
            do: "invalid_request_error",
            else: "context_length_exceeded"
          )
      }
    }
  end

  defp weather_tool(schema) do
    Tool.from_function!(
      name: "get_weather",
      description: "Get the current weather",
      input_schema: schema,
      handler: fn input, _opts -> input end
    )
  end

  defp write_gzip_cassette(request_body, response_body, opts \\ []) when is_map(request_body) do
    write_gzip_cassette([{request_body, response_body, opts}])
  end

  defp write_gzip_cassette(interactions) when is_list(interactions) do
    path =
      Path.join([
        System.tmp_dir!(),
        "beam_weaver_openai_#{System.unique_integer([:positive])}.yaml.gz"
      ])

    File.write!(path, :zlib.gzip(cassette_yaml(interactions)))
    on_exit(fn -> File.rm(path) end)
    path
  end

  defp cassette_yaml(interactions) do
    requests =
      Enum.map_join(interactions, "\n", fn interaction ->
        {request_body, _response_body, _opts} = normalize_interaction(interaction)

        """
        - body: !!binary |
            #{Base.encode64(BeamWeaver.JSON.encode!(request_body))}
          headers:
            authorization:
            - '**REDACTED**'
          method: POST
          uri: https://api.openai.com/v1/responses
        """
      end)

    responses =
      Enum.map_join(interactions, "\n", fn interaction ->
        {_request_body, response_body, opts} = normalize_interaction(interaction)
        headers = response_headers_yaml(opts)

        """
        - body:
            string: !!binary |
              #{Base.encode64(response_body(response_body))}
          headers:
        #{headers}
          status:
            code: 200
            message: OK
        """
      end)

    """
    requests:
    #{requests}
    responses:
    #{responses}
    """
  end

  defp normalize_interaction({request_body, response_body}), do: {request_body, response_body, []}

  defp normalize_interaction({request_body, response_body, opts}),
    do: {request_body, response_body, opts}

  defp response_headers_yaml(opts) do
    headers =
      opts
      |> Keyword.get(:response_headers, [{"content-type", Keyword.get(opts, :content_type, "application/json")}])
      |> BeamWeaver.Transport.Request.normalize_headers()

    Enum.map_join(headers, "\n", fn {name, value} ->
      """
            #{name}:
            - #{BeamWeaver.JSON.encode!(to_string(value))}\
      """
    end)
  end

  defp response_body(response_body) when is_binary(response_body), do: response_body
  defp response_body(response_body), do: BeamWeaver.JSON.encode!(response_body)

  test "GPT-6.3 Astra resolves with its limits, prices and Daybreak program" do
    model = Models.init_chat_model!("openai:gpt-6.3-astra")
    profile = model.profile

    assert %ChatModel{} = model
    assert profile.release_date == "2026-12-11"
    assert profile.max_context_tokens == 1_050_000
    assert profile.max_input_tokens == 922_000
    assert profile.max_output_tokens == 128_000
    assert profile.audio_inputs
    refute profile.temperature
    assert profile.reasoning_effort_levels == [:low, :medium, :high, :xhigh, :max]
    assert profile.extra.access_program == :daybreak_blue
    assert profile.extra.reasoning_modes == [:standard]
    assert profile.extra.pricing_modes == [:standard, :batch, :fast, :priority]
    assert profile.extra.flex_price_multiplier == nil
    refute Map.has_key?(profile.extra, :ultrafast_price_multiplier)
    assert profile.extra.background_completion_window_price_multipliers == %{"2h" => 0.7, "8h" => 0.6}

    assert %{
             input_price_per_mtok: 8.0,
             cached_input_price_per_mtok: 0.4,
             output_price_per_mtok: 40.0,
             cache_write_30m_price_per_mtok: 10.0,
             cache_write_12h_price_per_mtok: 20.0,
             higher_context_pricing_threshold_tokens: 272_000
           } = profile.extra

    assert :stop not in profile.supported_params_by_api.chat_completions
    assert :prediction not in profile.supported_params_by_api.chat_completions
  end

  test "GPT-6.3 Astra follows the GPT-6.2 request rules without Flex, Ultrafast or Pro mode" do
    completions = BeamWeaver.OpenAI.ChatCompletionsModel
    id = "gpt-6.3-astra"
    model = Models.init_chat_model!("openai:" <> id)
    messages = [Message.system("stable policy"), Message.user("question")]

    assert {:ok, %{"input" => [%{"role" => "developer"}, %{"role" => "user"}]} = body} =
             ChatModel.request_body(model, messages, reasoning_effort: :max, service_tier: :fast)

    assert body["reasoning"] == %{"effort" => "max"}
    assert body["service_tier"] == "fast"

    for adapter <- [ChatModel, completions], tier <- [:flex, :ultrafast] do
      expected = Atom.to_string(tier)

      assert {:error, %{type: :invalid_model_option, details: %{service_tier: ^expected}}} =
               adapter.request_body(adapter.new(model: id), messages, service_tier: tier)
    end

    assert {:error, %{type: :invalid_model_option, details: %{reasoning_mode: "pro"}}} =
             ChatModel.request_body(model, messages, reasoning: %{mode: "pro"})

    assert {:error, %{type: :invalid_model_option}} = ChatModel.request_body(model, messages, reasoning_effort: :none)

    assert {:error, %{details: %{alternative_api: :responses}}} =
             completions.request_body(completions.new(model: id), messages, tools: [%{"type" => "web_search"}])

    assert {:error, %{type: :unsupported_model_param, details: %{params: [:stop]}}} =
             CoreChatModel.invoke(Models.init_chat_model!("openai:" <> id, api: :chat_completions), "Hello",
               stop: ["END"]
             )

    # Ultrafast stays available where OpenAI offers it.
    assert {:ok, %{"service_tier" => "ultrafast"}} =
             ChatModel.request_body(ChatModel.new(model: "gpt-6.2-sol"), messages, service_tier: :ultrafast)
  end

  test "persistent reasoning sends the deadline with the clock tool and no effort" do
    model = Models.init_chat_model!("openai:gpt-6.3-astra")
    persistent = %{experimental: %{persistent: %{deadline: "24h"}}}

    assert ToolCalling.clock() == %{"type" => "clock"}

    assert {:ok, body} =
             ChatModel.request_body(model, [Message.user("Schedule the season")],
               reasoning: persistent,
               tools: [ToolCalling.clock()],
               background: true
             )

    assert body["reasoning"] == %{"experimental" => %{"persistent" => %{"deadline" => "24h"}}}
    assert body["tools"] == [%{"type" => "clock"}]

    assert {:error, %{type: :invalid_model_option, details: %{reasoning_effort: "high"}}} =
             ChatModel.request_body(model, [Message.user("Schedule the season")],
               reasoning: Map.put(persistent, :effort, "high"),
               tools: [ToolCalling.clock()]
             )
  end

  test "a passed persistent reasoning deadline is a spent budget, not an output limit" do
    message =
      Message.assistant("partial",
        status: "incomplete",
        response_metadata: %{incomplete_details: %{"reason" => "reasoning_deadline_exceeded"}}
      )

    assert %{turn_disposition: :budget_exhausted} = BeamWeaver.Provider.Outcome.classify(message)
  end

  test "Responses sends audio as a data URL or an uploaded file" do
    model = Models.init_chat_model!("openai:gpt-6.3-astra")
    alias BeamWeaver.Core.ContentBlock

    content = [
      ContentBlock.audio(%{data: "AAAA", mime_type: "audio/mpeg"}),
      ContentBlock.audio(%{file_id: "file-abc123"}),
      %{
        type: "input_audio",
        audio_url: "data:audio/pcm;base64,BBBB",
        format: %{type: "audio/pcm", sample_rate: 16_000}
      },
      %{type: :text, text: "What is said?"}
    ]

    assert {:ok, %{"input" => [%{"content" => parts}]}} = ChatModel.request_body(model, [Message.user(content)])

    assert parts == [
             %{"type" => "input_audio", "audio_url" => "data:audio/mpeg;base64,AAAA"},
             %{"type" => "input_audio", "file_id" => "file-abc123"},
             %{
               "type" => "input_audio",
               "audio_url" => "data:audio/pcm;base64,BBBB",
               "format" => %{"type" => "audio/pcm", "sample_rate" => 16_000}
             },
             %{"type" => "input_text", "text" => "What is said?"}
           ]
  end

  test "video understanding sends the video_read tool and video references" do
    model = Models.init_chat_model!("openai:gpt-6.3-astra")

    assert ToolCalling.video_read() == %{"type" => "video_read", "execution" => "server"}
    assert ToolCalling.video_read(execution: :client) == %{"type" => "video_read", "execution" => "client"}

    reference = %{type: "input_video_reference", execution: "server", file_id: "file-abc123"}

    assert {:ok, body} =
             ChatModel.request_body(model, [Message.user([reference, %{type: :text, text: "Where did it land?"}])],
               tools: [ToolCalling.video_read()]
             )

    assert body["tools"] == [%{"type" => "video_read", "execution" => "server"}]

    assert [
             %{
               "content" => [
                 %{"type" => "input_video_reference", "execution" => "server", "file_id" => "file-abc123"},
                 _
               ]
             }
           ] =
             body["input"]
  end

  test "Healthcare configurations resolve as Responses-only models at their base model's rates" do
    completions = BeamWeaver.OpenAI.ChatCompletionsModel
    messages = [Message.system("stable policy"), Message.user("question")]

    for {base, input, cached, output, developer?} <- [
          {"gpt-6.3-astra", 8.0, 0.4, 40.0, true},
          {"gpt-6.2-astra", 8.0, 0.4, 40.0, true},
          {"gpt-6.2-sol", 2.0, 0.1, 10.0, true},
          {"gpt-6-astra", 10.0, 1.0, 50.0, false},
          {"gpt-6.1-sol", 2.0, 0.1, 10.0, false},
          {"gpt-6.1-terra", 1.0, 0.05, 5.0, false},
          {"gpt-6-luna", 0.1, 0.01, 0.5, false}
        ] do
      id = base <> "-healthcare"
      model = Models.init_chat_model!("openai:" <> id)

      assert %ChatModel{} = model
      assert model.profile.extra.base_model == base
      assert model.profile.extra.availability == :eligible_customers
      assert model.profile.extra.input_price_per_mtok == input
      assert model.profile.extra.cached_input_price_per_mtok == cached
      assert model.profile.extra.output_price_per_mtok == output
      refute model.profile.chat_completions_api

      role = if developer?, do: "developer", else: "system"
      assert {:ok, %{"model" => ^id, "input" => [%{"role" => ^role} | _]}} = ChatModel.request_body(model, messages)

      assert {:error, %{details: %{alternative_api: :responses}}} =
               completions.request_body(completions.new(model: id), messages)
    end

    assert {:ok, %{"tools" => [%{"type" => "web_search", "external_web_access" => false}]}} =
             ChatModel.request_body(Models.init_chat_model!("openai:gpt-6.2-sol-healthcare"), messages,
               tools: [ToolCalling.web_search(type: "web_search", external_web_access: false)]
             )
  end

  test "models shut down on December 11 report as retired and current limits follow the model pages" do
    for id <- ~w(gpt-5 gpt-5-2025-08-07 gpt-5-mini gpt-5-nano gpt-5-pro o3 o3-2025-04-16 o3-pro gpt-4-turbo o4-mini) do
      assert {:error, %{type: :deprecated_model, details: %{status: :retired}}} =
               Models.ProfileRegistry.fetch(:openai, id)
    end

    assert {:error, %{details: %{status: :deprecated, shutdown_date: "2027-04-01", replacement: "gpt-6.2-sol"}}} =
             Models.ProfileRegistry.fetch(:openai, "gpt-5.1-2025-11-13")

    for id <- ~w(gpt-6-astra gpt-6-sol gpt-6-luna gpt-5.6-terra gpt-5.6-luna) do
      assert {:ok, %{max_input_tokens: 922_000, max_context_tokens: 1_050_000}} =
               Models.ProfileRegistry.fetch(:openai, id)
    end

    assert {:ok, %{max_input_tokens: 272_000, max_context_tokens: 400_000}} =
             Models.ProfileRegistry.fetch(:openai, "gpt-5.4-mini")

    assert {:ok, %{chat_completions_api: false}} = Models.ProfileRegistry.fetch(:openai, "gpt-6-cyber")
    assert {:ok, pro} = Models.ProfileRegistry.fetch(:openai, "gpt-5.5-pro")
    assert pro.extra.higher_context_pricing_threshold_tokens == 272_000

    assert {:ok, luna} = Models.ProfileRegistry.fetch(:openai, "gpt-6-luna")
    assert :stop not in luna.supported_params_by_api.chat_completions
    assert luna.extra.fast_mode_eu_data_residency
  end

  test "client video reads run as tool calls and go back as video output items" do
    tools =
      ToolCalling.client_video_tools(
        metadata: fn %{"video_id" => "checkout"}, _opts ->
          {:ok, %{duration_seconds: 12, width: 1920, height: 1080, source_fps: 30, has_audio: true}}
        end,
        read: fn %{"video_id" => "checkout", "start_seconds" => 1, "end_seconds" => 3}, _opts ->
          {:ok, %{frames: [%{timestamp_seconds: 1, image_url: "data:image/jpeg;base64,AAAA"}]}}
        end
      )

    assert Enum.map(tools, & &1.name) == ["video_read", "video_metadata"]
    model = Models.init_chat_model!("openai:gpt-6.3-astra")
    reference = %{type: "input_video_reference", execution: "client", video_id: "checkout"}
    question = Message.user([reference, %{type: :text, text: "Where does the price change?"}])

    assert {:ok, body} = ChatModel.request_body(model, [question], tools: tools)
    assert body["tools"] == [%{"type" => "video_read", "execution" => "client"}]

    read_call = %{
      "type" => "video_read_call",
      "id" => "vrc_1",
      "call_id" => "call_read",
      "execution" => "client",
      "status" => "completed",
      "video_id" => "checkout",
      "start_seconds" => 1,
      "end_seconds" => 3,
      "modalities" => ["frames"],
      "frames" => %{"fps" => 2, "size" => %{"width" => 768, "height" => 432}},
      "compression" => 0.05
    }

    metadata_call = %{
      "type" => "video_metadata_call",
      "id" => "vmc_1",
      "call_id" => "call_meta",
      "execution" => "client",
      "video_id" => "checkout"
    }

    response = %{
      "id" => "resp_video",
      "object" => "response",
      "status" => "completed",
      "model" => "gpt-6.3-astra",
      "output" => [metadata_call, read_call]
    }

    assert {:ok, reply} = Messages.response_to_message(response)

    assert [%ToolCall{name: "video_metadata", id: "call_meta"}, %ToolCall{name: "video_read", id: "call_read"}] =
             reply.tool_calls

    assert Enum.at(reply.tool_calls, 0).args == %{"video_id" => "checkout"}

    assert Enum.at(reply.tool_calls, 1).args == %{
             "video_id" => "checkout",
             "start_seconds" => 1,
             "end_seconds" => 3,
             "modalities" => ["frames"],
             "frames" => %{"fps" => 2, "size" => %{"width" => 768, "height" => 432}},
             "compression" => 0.05
           }

    [read_tool, metadata_tool] = tools

    results =
      for {tool, call} <- [{metadata_tool, Enum.at(reply.tool_calls, 0)}, {read_tool, Enum.at(reply.tool_calls, 1)}] do
        assert {:ok, %Message{role: :tool} = result} = Tool.invoke(tool, call)
        result
      end

    for opts <- [[store: false], [use_previous_response_id: true]] do
      assert {:ok, next} = ChatModel.request_body(model, [question, reply | results], [tools: tools] ++ opts)
      outputs = Enum.filter(next["input"], &String.ends_with?(&1["type"], "_call_output"))

      assert outputs == [
               %{
                 "type" => "video_metadata_call_output",
                 "call_id" => "call_meta",
                 "execution" => "client",
                 "output" => %{
                   "duration_seconds" => 12,
                   "width" => 1920,
                   "height" => 1080,
                   "source_fps" => 30,
                   "has_audio" => true
                 }
               },
               %{
                 "type" => "video_read_call_output",
                 "call_id" => "call_read",
                 "execution" => "client",
                 "status" => "completed",
                 "output" => %{"frames" => [%{"timestamp_seconds" => 1, "image_url" => "data:image/jpeg;base64,AAAA"}]}
               }
             ]

      # The calls go back as the items the model sent, never as function calls.
      refute Enum.any?(next["input"], &(&1["type"] in ["function_call", "function_call_output"]))

      if opts == [store: false] do
        assert Enum.map(Enum.filter(next["input"], &(&1["type"] =~ ~r/_call$/)), & &1["call_id"]) ==
                 ["call_meta", "call_read"]
      else
        assert next["previous_response_id"] == "resp_video"
        assert next["input"] == outputs
      end
    end

    unavailable =
      Message.tool("The clip is longer than this reader allows.", tool_call_id: "call_read", name: "video_read")

    assert {:ok, %{"input" => input}} = ChatModel.request_body(model, [question, reply, unavailable], store: false)
    assert %{"output" => "The clip is longer than this reader allows."} = List.last(input)
  end

  test "extra OpenAI models from the pricing page resolve with their rates" do
    for {id, input, cached, output} <- [
          {"gpt-6-astra-law", 10.0, 1.0, 50.0},
          {"gpt-rosalind-research", 5.0, 0.5, 25.0},
          {"gpt-rosalind-discovery", 5.0, 0.5, 25.0}
        ] do
      model = Models.init_chat_model!("openai:" <> id)
      assert %ChatModel{} = model
      refute model.profile.chat_completions_api
      assert model.profile.extra.availability == :trusted_access
      assert model.profile.extra.input_price_per_mtok == input
      assert model.profile.extra.cached_input_price_per_mtok == cached
      assert model.profile.extra.output_price_per_mtok == output
      assert {:ok, %{"model" => ^id}} = ChatModel.request_body(model, [Message.user("Hello")])
    end

    {:ok, law} = Models.ProfileRegistry.fetch(:openai, "gpt-6-astra-law")
    assert law.extra.base_model == "gpt-6-astra"
    assert law.extra.higher_context_pricing_threshold_tokens == 272_000
    assert {:ok, rosalind} = Models.ProfileRegistry.fetch(:openai, "gpt-rosalind-research")
    assert rosalind.release_date == "2026-09-08"
    refute Map.has_key?(rosalind.extra, :higher_context_pricing_threshold_tokens)

    for api <- [:responses, :chat_completions] do
      latest = Models.init_chat_model!("openai:chat-latest", api: api)
      assert latest.profile.max_context_tokens == 400_000
      assert latest.profile.max_input_tokens == 272_000
      assert latest.profile.extra.moving_alias
      assert latest.profile.extra.input_price_per_mtok == 5.0
    end

    for id <- ~w(gpt-image-2.5-flare gpt-image-2.5-sunburst gpt-image-2.5-flare-2026-09-08) do
      assert {:ok, image} = Models.ProfileRegistry.fetch(:openai, id)
      assert image.release_date == "2026-09-08"
      assert image.image_outputs
      assert image.extra.api_family == :images
      assert image.extra.image_output_price_per_mtok == 30.0

      assert {:error, %{details: %{alternative_api: :images}}} =
               ChatModel.request_body(Models.init_chat_model!("openai:" <> id), [Message.user("Draw a fox")])
    end
  end
end
