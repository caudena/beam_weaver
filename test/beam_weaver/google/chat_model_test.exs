defmodule BeamWeaver.Google.ChatModelTest do
  use ExUnit.Case

  alias BeamWeaver.Core.ChatModel, as: CoreChatModel
  alias BeamWeaver.Core.Message
  alias BeamWeaver.Core.Messages.ToolCall
  alias BeamWeaver.Core.Tool
  alias BeamWeaver.Google.ChatModel
  alias BeamWeaver.Google.Client
  alias BeamWeaver.Google.Tools
  alias BeamWeaver.Models
  alias BeamWeaver.Provider.MessageCodec

  test "Gemini 4 Hydrogen and Neon accept xhigh and use a 64K single request output limit" do
    for model_id <- ["gemini-4-hydrogen", "gemini-4-neon"] do
      model = Models.init_chat_model!("google:#{model_id}", thinking_level: :xhigh, automatic_continuation: false)
      messages = [Message.user("Hello")]

      assert {:ok, %{"generationConfig" => config}} = ChatModel.request_body(model, messages)
      assert config["thinkingConfig"]["thinkingLevel"] == :xhigh
      assert config["maxOutputTokens"] == 65_536
      assert model.profile.reasoning_effort_default == :high

      for opts <- [[thinking_level: :minimal], [thinking_budget: 1_000], [temperature: 0.5]] do
        assert {:error, %{type: :unsupported_model_param}} = ChatModel.request_body(model, messages, opts)
      end
    end
  end

  test "profile controls and continuation state survive request and response handling" do
    profile =
      BeamWeaver.Models.Profile.new(
        provider: :google,
        id: "fixture",
        reasoning_output: true,
        supported_params: [:thinking_level, :max_output_tokens, :response_format, :continuation_token],
        extra: %{thinking_levels: [:low, :high], default_max_output_tokens: 123}
      )

    model =
      ChatModel.new(
        model: "fixture",
        profile: profile,
        automatic_continuation: true,
        thinking_level: :high,
        api_key: "test-key"
      )

    assert {:ok, body} = ChatModel.request_body(model, [Message.user("Prove it")], continuation_token: "checkpoint")
    assert body["continuationToken"] == "checkpoint"
    assert body["generationConfig"]["thinkingConfig"]["thinkingLevel"] == :high
    assert {:ok, body} = ChatModel.request_body(model, [Message.user("Return JSON")], response_format: %{type: :object})
    assert body["generationConfig"]["maxOutputTokens"] == 123

    for opts <- [[cached_content: "cachedContents/123"], [thinking_level: :minimal], [temperature: 0.5]] do
      assert {:error, %{type: :unsupported_model_param}} = ChatModel.request_body(model, [Message.user("Hello")], opts)
    end

    response = %{
      "candidates" => [
        %{
          "content" => %{"role" => "model", "parts" => [%{"text" => ""}]},
          "finishReason" => "CONTINUATION",
          "continuationToken" => "next-checkpoint"
        }
      ]
    }

    assert {:ok, message} = BeamWeaver.Google.Messages.response_to_message(response)
    assert message.response_metadata.finish_reason == "CONTINUATION"
    assert message.response_metadata.continuation_token == "next-checkpoint"

    assert {:ok, invoked} =
             CoreChatModel.invoke(model, "Prove it",
               automatic_continuation: false,
               transport: BeamWeaver.TestSupport.Conformance.Fakes.Transport,
               transport_opts: [body: response]
             )

    assert invoked.response_metadata.continuation_token == "next-checkpoint"
    assert invoked.response_metadata.outcome.remote_status == :paused
    assert invoked.response_metadata.outcome.turn_disposition == :provider_pause
    assert invoked.response_metadata.outcome.result_completeness == :absent

    partial = %{message | content: "Part one of the proof"}
    assert %{remote_status: :paused, result_completeness: :partial} = BeamWeaver.Provider.Outcome.classify(partial)

    sse =
      "data: " <>
        Jason.encode!(response) <>
        "\n\n" <>
        "data: " <> Jason.encode!(%{"usageMetadata" => %{"totalTokenCount" => 32_800}}) <> "\n\n"

    assert {:ok, streamed} =
             sse
             |> BeamWeaver.Google.Streaming.response_from_sse_body()
             |> BeamWeaver.Google.Messages.response_to_message()

    assert streamed.response_metadata.continuation_token == "next-checkpoint"
  end

  test "namespace and client constructors read Google config defaults and derive endpoints" do
    with_config(
      :google,
      [
        api_key: "env-secret",
        base_url: "https://generativelanguage.googleapis.test/v1beta"
      ],
      fn ->
        model = BeamWeaver.Google.chat_model(default_headers: [{"x-test", "yes"}])
        client = Client.new(base_url: model.base_url, api_key: model.api_key)
        request = Client.request(client, model.model, :generate_content, %{}, [])

        assert model.model == "gemini-3.5-flash"
        assert model.api_key == "env-secret"

        assert request.url ==
                 "https://generativelanguage.googleapis.test/v1beta/models/gemini-3.5-flash:generateContent"

        assert {"x-goog-api-key", "env-secret"} in request.headers
      end
    )
  end

  defmodule UnusedTransport do
    @behaviour BeamWeaver.Transport

    @impl true
    def request(_request, _opts), do: raise("the client's own transport was used")
  end

  test "per-call api_key, transport and transport_opts override the client's own" do
    client = Client.new(api_key: "client-key", transport: UnusedTransport, transport_opts: [unused: true])

    assert {:ok, %{"candidates" => []}} =
             Client.generate_content(client, "gemini-3.5-flash", %{},
               api_key: "call-key",
               transport: BeamWeaver.TestSupport.Conformance.Fakes.Transport,
               transport_opts: [parent: self(), body: %{"candidates" => []}]
             )

    assert_received {:fake_transport_request, request}
    assert {"x-goog-api-key", "call-key"} in request.headers
  end

  test "request body supports system messages, tools, structured output, thinking, and safety" do
    tool =
      Tool.from_function!(
        name: "lookup",
        description: "Lookup a record",
        input_schema: %{type: :object, properties: %{id: %{type: :string}}},
        handler: fn _input, _opts -> :ok end
      )

    assert {:ok, body} =
             ChatModel.request_body(
               %ChatModel{
                 model: "gemini-3.5-flash",
                 temperature: 0.2,
                 thinking_budget: 128,
                 include_thoughts: true
               },
               [Message.system("follow policy"), Message.user("ping")],
               tools: [Tools.google_search(), tool],
               tool_choice: "lookup",
               response_format: %{
                 schema: %{type: :object, properties: %{answer: %{type: :string}}}
               },
               safety_settings: %{HARM_CATEGORY_DANGEROUS_CONTENT: :BLOCK_ONLY_HIGH}
             )

    assert body["systemInstruction"] == %{"parts" => [%{"text" => "follow policy"}]}
    assert body["contents"] == [%{"role" => "user", "parts" => [%{"text" => "ping"}]}]
    assert body["generationConfig"]["temperature"] == 0.2

    assert body["generationConfig"]["thinkingConfig"] == %{
             "thinkingBudget" => 128,
             "includeThoughts" => true
           }

    assert body["generationConfig"]["responseMimeType"] == "application/json"
    assert body["generationConfig"]["responseJsonSchema"]["type"] == "object"
    assert %{"googleSearch" => %{}} in body["tools"]
    assert [%{"functionDeclarations" => [declaration]}] = Enum.drop(body["tools"], 1)
    assert declaration["name"] == "lookup"

    assert body["toolConfig"]["functionCallingConfig"] == %{
             "mode" => "ANY",
             "allowedFunctionNames" => ["lookup"]
           }

    assert body["safetySettings"] == [
             %{
               "category" => "HARM_CATEGORY_DANGEROUS_CONTENT",
               "threshold" => "BLOCK_ONLY_HIGH"
             }
           ]
  end

  test "request body defaults bound tools to Google AUTO mode" do
    tool =
      Tool.from_function!(
        name: "lookup",
        description: "Lookup a record",
        input_schema: %{type: :object, properties: %{id: %{type: :string}}},
        handler: fn _input, _opts -> :ok end
      )

    assert {:ok, body} =
             ChatModel.request_body(
               %ChatModel{model: "gemini-3.5-flash"},
               [Message.user("ping")],
               tools: [tool]
             )

    assert body["toolConfig"]["functionCallingConfig"] == %{"mode" => "AUTO"}

    assert {:ok, disabled_body} =
             ChatModel.request_body(
               %ChatModel{model: "gemini-3.5-flash"},
               [Message.user("ping")],
               tools: [tool],
               tool_choice: false
             )

    refute Map.has_key?(disabled_body, "toolConfig")
  end

  test "structured output requests default to the Gemini profile output limit" do
    model = ChatModel.new(model: "fixture", profile: %{max_output_tokens: 321})

    assert {:ok, body} =
             ChatModel.request_body(
               model,
               [Message.user("return json")],
               response_format: %{
                 schema: %{type: :object, properties: %{answer: %{type: :string}}}
               }
             )

    assert body["generationConfig"]["responseMimeType"] == "application/json"
    assert body["generationConfig"]["responseJsonSchema"]["type"] == "object"
    assert body["generationConfig"]["maxOutputTokens"] == 321

    assert {:ok, explicit_body} =
             ChatModel.request_body(
               model,
               [Message.user("return short json")],
               response_format: %{
                 schema: %{type: :object, properties: %{answer: %{type: :string}}}
               },
               max_output_tokens: 1_024
             )

    assert explicit_body["generationConfig"]["maxOutputTokens"] == 1_024
  end

  test "request body removes unsupported JSON Schema keywords from function declarations" do
    tool =
      Tool.from_function!(
        name: "lookup",
        description: "Lookup a record",
        input_schema: %{
          "title" => "lookup_input",
          "type" => "object",
          "additionalProperties" => false,
          "properties" => %{
            "status" => %{"$ref" => "#/$defs/Status"},
            "filters" => %{
              "title" => "filters",
              "type" => "object",
              "additionalProperties" => false,
              "properties" => %{
                "query" => %{"title" => "query", "type" => "string"},
                "nullable_label" => %{"type" => ["string", "null"]},
                "tags" => %{
                  "type" => "array",
                  "items" => %{
                    "title" => "tag",
                    "type" => "string"
                  }
                }
              },
              "required" => ["query"]
            }
          },
          "required" => ["status", "filters"],
          "$defs" => %{
            "Status" => %{
              "title" => "status",
              "type" => "string",
              "enum" => ["open", "closed"],
              "default" => "open"
            }
          }
        },
        handler: fn _input, _opts -> :ok end
      )

    assert {:ok, body} =
             ChatModel.request_body(
               %ChatModel{model: "gemini-3.5-flash"},
               [Message.user("ping")],
               tools: [tool]
             )

    assert [%{"functionDeclarations" => [declaration]}] = body["tools"]
    parameters = declaration["parameters"]
    filters = parameters["properties"]["filters"]
    status = parameters["properties"]["status"]
    query = filters["properties"]["query"]
    nullable_label = filters["properties"]["nullable_label"]
    tag = filters["properties"]["tags"]["items"]

    assert parameters["type"] == "object"
    assert status == %{"type" => "string", "enum" => ["open", "closed"]}
    assert filters["type"] == "object"
    assert query["type"] == "string"
    assert nullable_label == %{"type" => "string", "nullable" => true}
    assert tag["type"] == "string"
    assert parameters["required"] == ["status", "filters"]
    assert filters["required"] == ["query"]

    refute Map.has_key?(parameters, "$defs")
    refute Map.has_key?(parameters, "title")
    refute Map.has_key?(parameters, "additionalProperties")
    refute Map.has_key?(status, "title")
    refute Map.has_key?(status, "default")
    refute Map.has_key?(status, "$ref")
    refute Map.has_key?(filters, "title")
    refute Map.has_key?(filters, "additionalProperties")
    refute Map.has_key?(query, "title")
    refute Map.has_key?(tag, "title")
  end

  test "request body ignores internal tracing metadata for Google param validation" do
    assert {:ok, body} =
             ChatModel.request_body(
               %ChatModel{model: "gemini-3.5-flash"},
               [Message.user("ping")],
               metadata: %{source: :compact_conversation}
             )

    assert body["contents"] == [%{"role" => "user", "parts" => [%{"text" => "ping"}]}]
    refute Map.has_key?(body, "metadata")
  end

  test "request body keeps conversation summaries in contents before replayed tool calls" do
    call = %ToolCall{
      id: "call-1",
      name: "lookup",
      args: %{"q" => "beam"},
      thought_signature: "sig-a"
    }

    assert {:ok, body} =
             ChatModel.request_body(
               %ChatModel{model: "gemini-3.5-flash"},
               [
                 Message.system("follow policy"),
                 Message.system("Conversation summary:\nprevious context",
                   metadata: %{conversation_history_path: "/conversation_history/summary.md"}
                 ),
                 Message.assistant("", tool_calls: [call]),
                 Message.tool("found", tool_call_id: "call-1", name: "lookup")
               ]
             )

    assert body["systemInstruction"] == %{"parts" => [%{"text" => "follow policy"}]}

    assert body["contents"] == [
             %{"role" => "user", "parts" => [%{"text" => "Conversation summary:\nprevious context"}]},
             %{
               "role" => "model",
               "parts" => [
                 %{
                   "functionCall" => %{"name" => "lookup", "args" => %{"q" => "beam"}},
                   "thoughtSignature" => "sig-a"
                 }
               ]
             },
             %{
               "role" => "user",
               "parts" => [
                 %{
                   "functionResponse" => %{
                     "id" => "call-1",
                     "name" => "lookup",
                     "response" => %{"content" => "found"}
                   }
                 }
               ]
             }
           ]
  end

  test "request body merges completed tool results and a following steer into one user content" do
    first_call = %ToolCall{
      id: "call-1",
      name: "lookup",
      args: %{"q" => "beam"},
      thought_signature: "sig-a"
    }

    second_call = %ToolCall{
      id: "call-2",
      name: "lookup",
      args: %{"q" => "weaver"},
      thought_signature: "sig-b"
    }

    assert {:ok, body} =
             ChatModel.request_body(
               %ChatModel{model: "gemini-3.5-flash"},
               [
                 Message.user("Find the record"),
                 Message.assistant("", tool_calls: [first_call, second_call]),
                 Message.tool("found beam", tool_call_id: "call-1", name: "lookup"),
                 Message.tool("found weaver", tool_call_id: "call-2", name: "lookup"),
                 Message.user("Use that result and also address the correction")
               ]
             )

    assert [
             %{"role" => "user", "parts" => [%{"text" => "Find the record"}]},
             %{"role" => "model"},
             %{
               "role" => "user",
               "parts" => [
                 %{
                   "functionResponse" => %{
                     "id" => "call-1",
                     "name" => "lookup",
                     "response" => %{"content" => "found beam"}
                   }
                 },
                 %{
                   "functionResponse" => %{
                     "id" => "call-2",
                     "name" => "lookup",
                     "response" => %{"content" => "found weaver"}
                   }
                 },
                 %{"text" => "Use that result and also address the correction"}
               ]
             }
           ] = body["contents"]
  end

  test "Gemini tool responses include a file URI, display name and video processing mode" do
    video =
      BeamWeaver.Core.ContentBlock.video(
        file_id: "https://generativelanguage.googleapis.com/v1beta/files/example",
        mime_type: "video/mp4",
        metadata: %{display_name: "clip.mp4", media_processing: :agentic}
      )

    audio = BeamWeaver.Core.ContentBlock.audio(data: "AAAA", mime_type: "audio/wav")
    model = BeamWeaver.Models.init_chat_model!("google:gemini-4-carbon")
    tool = Message.tool(["Here is the media.", video, audio], name: "find_media", tool_call_id: "call-1")
    assert {:ok, body} = ChatModel.request_body(model, [tool])

    assert [%{"parts" => [%{"functionResponse" => %{"parts" => [video_part, audio_part]}}]}] = body["contents"]

    assert video_part == %{
             "fileData" => %{
               "fileUri" => "https://generativelanguage.googleapis.com/v1beta/files/example",
               "mimeType" => "video/mp4",
               "displayName" => "clip.mp4"
             },
             "mediaProcessing" => "AGENTIC"
           }

    assert audio_part == %{"inlineData" => %{"mimeType" => "audio/wav", "data" => "AAAA"}}
  end

  test "deprecated Gemini model IDs return replacement guidance" do
    for {id, replacement} <- [
          {"gemini-2.5-pro", "gemini-3.8-flash"},
          {"gemini-2.5-flash", "gemini-3.5-flash-lite"},
          {"gemini-4-argon", "gemini-4-carbon"}
        ] do
      assert {:error, %{type: :deprecated_model, details: %{replacement: ^replacement}}} =
               BeamWeaver.Models.ProfileRegistry.fetch(:google, id)
    end
  end

  test "request body nests screenshot bytes inside a Gemini function response" do
    assert {:ok, body} =
             ChatModel.request_body(
               %ChatModel{model: "gemini-3.7-flash"},
               [
                 Message.tool(
                   [
                     BeamWeaver.Core.ContentBlock.text("browser observation"),
                     BeamWeaver.Core.ContentBlock.image(%{
                       data: "png-bytes",
                       mime_type: "image/png"
                     })
                   ],
                   tool_call_id: "call-browser",
                   name: "browser_use"
                 )
               ]
             )

    assert body["contents"] == [
             %{
               "role" => "user",
               "parts" => [
                 %{
                   "functionResponse" => %{
                     "id" => "call-browser",
                     "name" => "browser_use",
                     "response" => %{"content" => "browser observation"},
                     "parts" => [
                       %{
                         "inlineData" => %{
                           "mimeType" => "image/png",
                           "data" => "png-bytes"
                         }
                       }
                     ]
                   }
                 }
               ]
             }
           ]
  end

  test "request body sends images, audio and video given by file_id as file data" do
    file = "https://generativelanguage.googleapis.com/v1beta/files/abc123"

    for {block, mime_type} <- [
          {BeamWeaver.Core.ContentBlock.image(file_id: file, mime_type: "image/jpeg"), "image/jpeg"},
          {BeamWeaver.Core.ContentBlock.audio(file_id: file, mime_type: "audio/wav"), "audio/wav"},
          {BeamWeaver.Core.ContentBlock.video(file_id: file, mime_type: "video/webm"), "video/webm"}
        ] do
      assert {:ok, body} =
               ChatModel.request_body(%ChatModel{model: "gemini-3.5-flash"}, [Message.user([block])])

      assert [%{"parts" => [%{"fileData" => %{"mimeType" => ^mime_type, "fileUri" => ^file}}]}] = body["contents"]
    end
  end

  test "request body sends a file given by URL as file data" do
    url = "https://acme.example/manuals/returns.pdf"

    assert {:ok, body} =
             ChatModel.request_body(
               %ChatModel{model: "gemini-3.5-flash"},
               [
                 Message.user([
                   BeamWeaver.Core.ContentBlock.text("Summarize the returns policy."),
                   BeamWeaver.Core.ContentBlock.file(url: url, mime_type: "application/pdf")
                 ])
               ]
             )

    assert body["contents"] == [
             %{
               "role" => "user",
               "parts" => [
                 %{"text" => "Summarize the returns policy."},
                 %{"fileData" => %{"mimeType" => "application/pdf", "fileUri" => url}}
               ]
             }
           ]
  end

  test "request body does not merge unrelated adjacent user turns" do
    assert {:ok, body} =
             ChatModel.request_body(
               %ChatModel{model: "gemini-3.5-flash"},
               [Message.user("first"), Message.user("second")]
             )

    assert body["contents"] == [
             %{"role" => "user", "parts" => [%{"text" => "first"}]},
             %{"role" => "user", "parts" => [%{"text" => "second"}]}
           ]
  end

  test "a profile that forbids prefilling rejects non-empty final model turns" do
    tool_call = %ToolCall{id: "call-1", name: "lookup", args: %{"q" => "beam"}}

    profile = BeamWeaver.Models.Profile.new(extra: %{prefilled_model_turns: false})
    model = ChatModel.new(model: "fixture", profile: profile)

    for final_message <- [
          Message.assistant("Translation:"),
          Message.assistant("", tool_calls: [tool_call])
        ] do
      assert {:error, error} =
               ChatModel.request_body(model, [Message.user("Translate hello"), final_message])

      assert error.type == :invalid_message
      assert error.message == "Google model requests cannot end with a non-empty model turn"
      assert error.details.provider == :google
      assert error.details.model == model.model
      assert error.details.role == :model
      assert error.details.requirement == :final_user_or_tool_turn
    end
  end

  test "prefilled final model turn validation is profile-scoped and ignores empty turns" do
    profile = BeamWeaver.Models.Profile.new(extra: %{prefilled_model_turns: false})
    latest = ChatModel.new(model: "fixture", profile: profile)
    tool_call = %ToolCall{id: "call-1", name: "lookup", args: %{"q" => "beam"}}

    assert {:ok, latest_body} =
             ChatModel.request_body(latest, [
               Message.user("Translate hello"),
               Message.assistant("")
             ])

    assert List.last(latest_body["contents"]) == %{"role" => "model", "parts" => []}

    assert {:ok, tool_result_body} =
             ChatModel.request_body(latest, [
               Message.user("Find beam"),
               Message.assistant("", tool_calls: [tool_call]),
               Message.tool("found", tool_call_id: "call-1", name: "lookup")
             ])

    assert List.last(tool_result_body["contents"])["role"] == "user"

    legacy = ChatModel.new(model: "fixture", profile: %{extra: %{prefilled_model_turns: true}})

    assert {:ok, legacy_body} =
             ChatModel.request_body(legacy, [
               Message.user("Translate hello"),
               Message.assistant("Translation:")
             ])

    assert List.last(legacy_body["contents"]) == %{
             "role" => "model",
             "parts" => [%{"text" => "Translation:"}]
           }
  end

  test "request body encodes assistant tool-call history as Gemini function calls" do
    call = %ToolCall{
      id: "call-1",
      name: "lookup",
      args: %{"q" => "beam"},
      thought_signature: "sig-a"
    }

    assert {:ok, body} =
             ChatModel.request_body(
               %ChatModel{model: "gemini-3.5-flash"},
               [
                 Message.user("ping"),
                 Message.assistant(
                   [
                     %{
                       type: :tool_call,
                       id: "call-1",
                       name: "lookup",
                       args: %{"q" => "beam"},
                       thought_signature: "sig-a"
                     }
                   ],
                   tool_calls: [call]
                 )
               ]
             )

    assert body["contents"] == [
             %{"role" => "user", "parts" => [%{"text" => "ping"}]},
             %{
               "role" => "model",
               "parts" => [
                 %{
                   "functionCall" => %{"name" => "lookup", "args" => %{"q" => "beam"}},
                   "thoughtSignature" => "sig-a"
                 }
               ]
             }
           ]
  end

  test "request body preserves thought signatures from restored content metadata" do
    message =
      Message.assistant([
        %{
          "type" => "reasoning",
          "reasoning" => "thinking",
          "metadata" => %{"thoughtSignature" => "sig-reasoning"}
        },
        %{
          "type" => "tool_call",
          "id" => "call-1",
          "name" => "lookup",
          "args" => %{"q" => "beam"},
          "metadata" => %{"thoughtSignature" => "sig-call"}
        }
      ])

    assert {:ok, body} =
             ChatModel.request_body(
               %ChatModel{model: "gemini-3.5-flash"},
               [Message.user("ping"), message]
             )

    assert body["contents"] == [
             %{"role" => "user", "parts" => [%{"text" => "ping"}]},
             %{
               "role" => "model",
               "parts" => [
                 %{
                   "thought" => true,
                   "text" => "thinking",
                   "thoughtSignature" => "sig-reasoning"
                 },
                 %{
                   "functionCall" => %{"name" => "lookup", "args" => %{"q" => "beam"}},
                   "thoughtSignature" => "sig-call"
                 }
               ]
             }
           ]
  end

  test "a signed text part of a reply goes back with its signature" do
    assert {:ok, reply} =
             MessageCodec.decode(
               %{
                 "candidates" => [
                   %{
                     "finishReason" => "STOP",
                     "content" => %{
                       "role" => "model",
                       "parts" => [
                         %{"text" => "Checking the order.", "thought" => true, "thoughtSignature" => "sig-thought"},
                         %{"text" => "Order A-1001 shipped.", "thoughtSignature" => "sig-text"}
                       ]
                     }
                   }
                 ]
               },
               provider: :google
             )

    assert {:ok, body} =
             ChatModel.request_body(%ChatModel{model: "gemini-3.5-flash"}, [Message.user("Where is A-1001?"), reply])

    assert List.last(body["contents"]) == %{
             "role" => "model",
             "parts" => [
               %{"text" => "Checking the order.", "thought" => true, "thoughtSignature" => "sig-thought"},
               %{"text" => "Order A-1001 shipped.", "thoughtSignature" => "sig-text"}
             ]
           }
  end

  test "decoded Gemini function calls preserve thought signatures for replay without duplicating call blocks in content" do
    long_signature = String.duplicate("sig-a", 1_000)

    assert {:ok, decoded} =
             MessageCodec.decode(
               %{
                 "responseId" => "google-response-1",
                 "candidates" => [
                   %{
                     "finishReason" => "STOP",
                     "content" => %{
                       "role" => "model",
                       "parts" => [
                         %{
                           "functionCall" => %{"name" => "lookup", "args" => %{"q" => "beam"}},
                           "thoughtSignature" => long_signature
                         }
                       ]
                     }
                   }
                 ],
                 "usageMetadata" => %{"promptTokenCount" => 3, "candidatesTokenCount" => 4}
               },
               provider: :google
             )

    assert decoded.content == ""
    assert [%ToolCall{name: "lookup", thought_signature: ^long_signature}] = decoded.tool_calls
    refute Map.has_key?(decoded.response_metadata, :raw_provider_response)
    refute Map.has_key?(decoded.response_metadata, "raw_provider_response")
  end

  test "function calls without an id get one that no other call of the thread has" do
    response = %{
      "candidates" => [
        %{
          "content" => %{
            "role" => "model",
            "parts" => [
              %{"functionCall" => %{"name" => "lookup", "args" => %{"q" => "a"}}},
              %{"functionCall" => %{"name" => "lookup", "args" => %{"q" => "b"}}}
            ]
          }
        }
      ]
    }

    ids =
      for _turn <- 1..2,
          {:ok, message} = BeamWeaver.Google.Messages.response_to_message(response),
          call <- message.tool_calls,
          do: call.id

    assert length(ids) == 4
    assert ids == Enum.uniq(ids)
  end

  test "merging streamed responses tolerates chunks without candidates or parts" do
    body = """
    data: {"candidates":[{"content":{"role":"model","parts":[{"text":"hello"}]}}]}

    data: {"usageMetadata":{"promptTokenCount":3,"candidatesTokenCount":2,"totalTokenCount":5}}
    """

    # A usageMetadata-only / finishReason-only chunk has no candidates.content.parts;
    # previously get_in returned nil and Enum.flat_map raised on the Atom.
    assert {:ok, %BeamWeaver.Core.Message{content: content}} =
             body
             |> BeamWeaver.Google.Streaming.response_from_sse_body()
             |> BeamWeaver.Google.Messages.response_to_message()

    assert inspect(content) =~ "hello"
  end

  test "merging streamed responses coalesces many adjacent text parts in order" do
    body =
      1..1_000
      |> Enum.map_join("\n\n", fn _index ->
        ~s(data: {"candidates":[{"content":{"role":"model","parts":[{"text":"x"}]}}]})
      end)

    response = BeamWeaver.Google.Streaming.response_from_sse_body(body)

    assert [%{"text" => text}] = get_in(response, ["candidates", Access.at(0), "content", "parts"])
    assert byte_size(text) == 1_000
    assert text == String.duplicate("x", 1_000)
  end

  test "stream_response reconstructs Gemini function calls from SSE parts" do
    body = """
    data: {"responseId":"google-stream-1","candidates":[{"index":0,"content":{"role":"model","parts":[{"text":"plan ","thought":true},{"functionCall":{"id":"call-1","name":"lookup","args":{"q":"beam"}},"thoughtSignature":"sig-call"}]},"finishReason":"STOP","finishMessage":"Model generated function call(s)."}],"usageMetadata":{"promptTokenCount":3,"candidatesTokenCount":4,"thoughtsTokenCount":2,"totalTokenCount":9}}
    """

    tool =
      Tool.from_function!(
        name: "lookup",
        description: "Lookup a record",
        input_schema: %{type: :object, properties: %{q: %{type: :string}}},
        handler: fn _input, _opts -> :ok end
      )

    model =
      ChatModel.new(
        model: "gemini-3.5-flash",
        api_key: "google-secret",
        transport: BeamWeaver.TestSupport.Conformance.Fakes.Transport,
        transport_opts: [
          expect: %{
            method: :post,
            path: "/models/gemini-3.5-flash:streamGenerateContent?alt=sse",
            json: %{
              "contents" => [%{"role" => "user", "parts" => [%{"text" => "stream"}]}],
              "tools" => [
                %{
                  "functionDeclarations" => [
                    %{
                      "name" => "lookup",
                      "description" => "Lookup a record",
                      "parameters" => %{
                        "type" => "object",
                        "properties" => %{"q" => %{"type" => "string"}}
                      }
                    }
                  ]
                }
              ],
              "toolConfig" => %{"functionCallingConfig" => %{"mode" => "AUTO"}}
            }
          },
          body: body
        ]
      )

    assert {:ok, response} = ChatModel.stream_response(model, [Message.user("stream")], tools: [tool])
    assert Message.text(response) == ""
    assert response.status == "STOP"
    assert response.metadata.finish_message == "Model generated function call(s)."
    assert response.usage_metadata.output_token_details.reasoning == 2

    assert [
             %ToolCall{
               id: "call-1",
               name: "lookup",
               args: %{"q" => "beam"},
               thought_signature: "sig-call"
             }
           ] = response.tool_calls
  end

  test "stream_typed_events uses Google's typed SSE parser" do
    body = """
    data: {"candidates":[{"content":{"role":"model","parts":[{"text":"pong"}]},"finishReason":"STOP"}]}
    """

    model =
      ChatModel.new(
        api_key: "google-secret",
        transport: BeamWeaver.TestSupport.Conformance.Fakes.Transport,
        transport_opts: [
          expect: %{
            method: :post,
            path: "/models/gemini-3.5-flash:streamGenerateContent?alt=sse"
          },
          body: body
        ]
      )

    assert {:ok, stream} =
             CoreChatModel.stream_typed_events(model, [Message.user("stream")])

    events = Enum.to_list(stream)

    assert Enum.any?(events, &match?(%{event: %BeamWeaver.Stream.Events.Token{text: "pong"}}, &1))
    assert Enum.all?(events, &(&1.metadata.provider == :google))

    assert [%{event: %BeamWeaver.Stream.Events.Done{result: response}}] =
             Enum.filter(events, &match?(%{event: %BeamWeaver.Stream.Events.Done{}}, &1))

    assert get_in(response, ["candidates", Access.at(0), "finishReason"]) == "STOP"
  end

  test "exact typed streaming commits function calls, grounding and usage-only trailers once" do
    body = """
    data: {"responseId":"google-exact","candidates":[{"content":{"role":"model","parts":[{"functionCall":{"id":"call-native","name":"lookup","args":{"q":"Caudena"}},"thoughtSignature":"sig-native"}]},"finishReason":"STOP","groundingMetadata":{"webSearchQueries":["Caudena"]}}]}

    data: {"usageMetadata":{"promptTokenCount":12,"candidatesTokenCount":5,"totalTokenCount":17}}

    """

    model =
      ChatModel.new(
        api_key: "test",
        transport: BeamWeaver.TestSupport.Conformance.Fakes.Transport,
        transport_opts: [body: body]
      )

    assert {:ok, stream} = CoreChatModel.stream_exact_typed_events(model, ~s({"contents":[]}))
    events = Enum.to_list(stream)

    assert [%{event: %BeamWeaver.Stream.Events.Done{result: response}}] =
             Enum.filter(events, &match?(%{event: %BeamWeaver.Stream.Events.Done{}}, &1))

    assert {:ok, message} = BeamWeaver.Google.Messages.response_to_message(response)

    assert [%{event: %BeamWeaver.Stream.Events.Message{message: ^message}}, %{event: %BeamWeaver.Stream.Events.Done{}}] =
             Enum.take(events, -2)

    assert [%ToolCall{id: "call-native", name: "lookup", thought_signature: "sig-native"}] = message.tool_calls
    assert message.usage_metadata.total_tokens == 17
    assert message.response_metadata.grounding_metadata["webSearchQueries"] == ["Caudena"]
    assert message.status == "STOP"
  end

  test "an incomplete typed stream cannot be promoted to a complete answer" do
    body =
      "data: " <> Jason.encode!(%{"candidates" => [%{"content" => %{"parts" => [%{"text" => "partial"}]}}]}) <> "\n\n"

    model =
      ChatModel.new(
        api_key: "test",
        transport: BeamWeaver.TestSupport.Conformance.Fakes.Transport,
        transport_opts: [body: body]
      )

    assert {:ok, stream} = CoreChatModel.stream_exact_typed_events(model, ~s({"contents":[]}))
    events = Enum.to_list(stream)
    assert %{event: %BeamWeaver.Stream.Events.Error{error: %{type: :invalid_provider_stream}}} = List.last(events)
    refute Enum.any?(events, &match?(%{event: %BeamWeaver.Stream.Events.Done{}}, &1))
  end

  test "request body covers Gemini OpenAPI generation and tool config fields" do
    assert {:ok, body} =
             ChatModel.request_body(
               %ChatModel{model: "gemini-3.5-flash"},
               [Message.user("ping")],
               candidate_count: 2,
               frequency_penalty: 0.1,
               presence_penalty: 0.2,
               logprobs: 4,
               response_logprobs: true,
               response_format_config: %{"type" => "json"},
               response_modalities: ["TEXT"],
               media_resolution: "MEDIA_RESOLUTION_MEDIUM",
               seed: 42,
               speech_config: %{
                 "voiceConfig" => %{
                   "prebuiltVoiceConfig" => %{"voiceName" => "Kore"}
                 }
               },
               generation_config: %{"futureGenerationField" => "preserved"},
               tools: [
                 Tools.file_search(["fileSearchStores/store_123"]),
                 Tools.google_maps(),
                 Tools.mcp_servers([%{name: "servers/context"}])
               ],
               tool_choice: :auto,
               include_server_side_tool_invocations: true,
               retrieval_config: %{"latLng" => %{"latitude" => 1.0, "longitude" => 2.0}},
               service_tier: "PRIORITY",
               store: true
             )

    assert body["serviceTier"] == "PRIORITY"
    assert body["store"] == true

    assert body["generationConfig"] == %{
             "candidateCount" => 2,
             "frequencyPenalty" => 0.1,
             "presencePenalty" => 0.2,
             "logprobs" => 4,
             "responseLogprobs" => true,
             "responseFormat" => %{"type" => "json"},
             "responseModalities" => ["TEXT"],
             "mediaResolution" => "MEDIA_RESOLUTION_MEDIUM",
             "seed" => 42,
             "speechConfig" => %{
               "voiceConfig" => %{
                 "prebuiltVoiceConfig" => %{"voiceName" => "Kore"}
               }
             },
             "futureGenerationField" => "preserved"
           }

    assert %{"fileSearch" => %{"fileSearchStoreNames" => ["fileSearchStores/store_123"]}} in body[
             "tools"
           ]

    assert %{"googleMaps" => %{}} in body["tools"]
    assert %{"mcpServers" => [%{"name" => "servers/context"}]} in body["tools"]

    assert body["toolConfig"] == %{
             "functionCallingConfig" => %{"mode" => "AUTO"},
             "includeServerSideToolInvocations" => true,
             "retrievalConfig" => %{"latLng" => %{"latitude" => 1.0, "longitude" => 2.0}}
           }
  end

  test "invokes Gemini Developer API through fake transport and normalizes metadata" do
    model =
      ChatModel.new(
        model: "gemini-3.5-flash",
        api_key: "google-secret",
        transport: BeamWeaver.TestSupport.Conformance.Fakes.Transport,
        transport_opts: [
          parent: self(),
          headers: [{"x-request-id", "req_google"}, {"x-gemini-service-tier", "priority-header"}],
          expect: %{
            method: :post,
            path: "/models/gemini-3.5-flash:generateContent",
            json: %{
              "contents" => [%{"role" => "user", "parts" => [%{"text" => "ping"}]}]
            }
          },
          body: %{
            "responseId" => "resp_google",
            "modelVersion" => "gemini-3.5-flash",
            "modelStatus" => %{"status" => "STABLE"},
            "candidates" => [
              %{
                "index" => 0,
                "finishReason" => "STOP",
                "finishMessage" => "complete",
                "content" => %{
                  "role" => "model",
                  "parts" => [%{"text" => "pong"}]
                },
                "tokenCount" => 4,
                "avgLogprobs" => -0.01,
                "logprobsResult" => %{"topCandidates" => []},
                "safetyRatings" => [%{"category" => "HARM_CATEGORY_TEST", "probability" => "LOW"}],
                "citationMetadata" => %{"citationSources" => [%{"startIndex" => 0}]},
                "groundingMetadata" => %{"webSearchQueries" => ["beam weaver"]},
                "urlContextMetadata" => %{
                  "urlMetadata" => [%{"retrievedUrl" => "https://example.test"}]
                }
              }
            ],
            "usageMetadata" => %{
              "promptTokenCount" => 2,
              "promptTokensDetails" => [%{"modality" => "TEXT", "tokenCount" => 2}],
              "candidatesTokenCount" => 3,
              "candidatesTokensDetails" => [%{"modality" => "TEXT", "tokenCount" => 3}],
              "thoughtsTokenCount" => 1,
              "cachedContentTokenCount" => 1,
              "cacheTokensDetails" => [%{"modality" => "TEXT", "tokenCount" => 1}],
              "toolUsePromptTokenCount" => 2,
              "toolUsePromptTokensDetails" => [%{"modality" => "TEXT", "tokenCount" => 2}],
              "totalTokenCount" => 6,
              "serviceTier" => "PRIORITY"
            }
          }
        ]
      )

    assert {:ok, response} = CoreChatModel.invoke(model, [Message.user("ping")])
    assert Message.text(response) == "pong"

    assert response.usage_metadata == %{
             input_tokens: 2,
             output_tokens: 4,
             total_tokens: 6,
             input_token_details: %{
               cache_read: 1,
               prompt_tokens_details: [%{"modality" => "TEXT", "tokenCount" => 2}],
               cache_tokens_details: [%{"modality" => "TEXT", "tokenCount" => 1}],
               tool_use_prompt: 2,
               tool_use_prompt_tokens_details: [%{"modality" => "TEXT", "tokenCount" => 2}]
             },
             output_token_details: %{
               reasoning: 1,
               candidates_tokens_details: [%{"modality" => "TEXT", "tokenCount" => 3}]
             },
             service_tier: "PRIORITY"
           }

    assert response.response_metadata.model.provider == :google
    assert response.response_metadata.headers == %{x_gemini_service_tier: "priority-header"}
    assert response.response_metadata.service_tier == "priority-header"
    assert response.response_metadata.usage.reasoning_tokens == 1
    assert response.response_metadata.usage.service_tier == "PRIORITY"
    assert response.response_metadata.usage.input_token_details.tool_use_prompt == 2
    assert response.response_metadata.safety.finish_reason == "STOP"
    assert response.response_metadata.finish_message == "complete"
    assert response.response_metadata.model_status == %{"status" => "STABLE"}
    assert response.response_metadata.candidate_token_count == 4
    assert response.response_metadata.avg_logprobs == -0.01

    assert response.response_metadata.citations == %{
             "citationSources" => [%{"startIndex" => 0}]
           }

    assert response.response_metadata.grounding.grounding_metadata["webSearchQueries"] == [
             "beam weaver"
           ]

    assert response.response_metadata.grounding.web_search_queries == ["beam weaver"]

    assert response.response_metadata.grounding.citations["citationSources"] == [
             %{"startIndex" => 0}
           ]

    assert response.response_metadata.transport.request_id == "resp_google"

    assert_received {:fake_transport_request, request}
    assert {"x-goog-api-key", "google-secret"} in request.headers
  end

  test "unsupported Gemini 3.5 output modalities fail before transport by default" do
    assert {:ok, model} =
             Models.init_chat_model("google:gemini-3.5-flash",
               response_modalities: ["IMAGE"],
               transport: BeamWeaver.TestSupport.Conformance.Fakes.Transport,
               transport_opts: [parent: self()]
             )

    assert {:error, error} = CoreChatModel.invoke(model, [Message.user("draw this")])
    assert error.type == :unsupported_feature
    assert error.details.provider == :google
    assert error.details.model == "gemini-3.5-flash"
    assert error.details.feature == :image_output

    refute_received {:fake_transport_request, _request}
  end

  test "provider message protocols route google through the native translator" do
    assert {:ok, encoded} = MessageCodec.encode(Message.user("hello"), provider: :google)
    assert encoded == %{"role" => "user", "parts" => [%{"text" => "hello"}]}

    assert {:ok, decoded} =
             MessageCodec.decode(
               %{
                 "candidates" => [
                   %{
                     "content" => %{"role" => "model", "parts" => [%{"text" => "hi"}]}
                   }
                 ]
               },
               provider: :google
             )

    assert Message.text(decoded) == "hi"
  end

  test "token counting uses Gemini countTokens endpoint" do
    model =
      ChatModel.new(
        model: "gemini-3.5-flash",
        api_key: "google-secret",
        transport: BeamWeaver.TestSupport.Conformance.Fakes.Transport,
        transport_opts: [
          expect: %{
            method: :post,
            path: "/models/gemini-3.5-flash:countTokens",
            # `contents` and `generateContentRequest` are mutually exclusive; with
            # no systemInstruction/generationConfig the body carries only contents.
            json: %{
              "contents" => [%{"role" => "user", "parts" => [%{"text" => "count me"}]}]
            }
          },
          body: %{"totalTokens" => 4}
        ]
      )

    assert {:ok, 4} = ChatModel.count_tokens(model, "count me")
  end

  test "labels belong to the request and token counting includes tools and cached context" do
    model = ChatModel.new(model: "gemini-3.5-flash", labels: %{team: "support"})
    messages = [Message.user("look it up")]
    opts = [tools: [Tools.google_search()]]

    assert {:ok, body} = ChatModel.request_body(model, messages, opts)
    assert body["labels"] == %{"team" => "support"}
    refute Map.has_key?(body["generationConfig"] || %{}, "labels")

    assert {:ok, %{"generateContentRequest" => count_request} = count_body} =
             ChatModel.count_tokens_body(model, messages, opts)

    assert count_request["tools"] == [%{"googleSearch" => %{}}]
    assert count_request["model"] == "models/gemini-3.5-flash"
    refute Map.has_key?(count_body, "contents")

    assert {:ok, %{"generateContentRequest" => cached_request}} =
             ChatModel.count_tokens_body(model, messages, cached_content: "cachedContents/example")

    assert cached_request["cachedContent"] == "cachedContents/example"
  end

  test "token counting wraps system instruction in a single generateContentRequest" do
    model =
      ChatModel.new(
        model: "gemini-3.5-flash",
        api_key: "google-secret",
        transport: BeamWeaver.TestSupport.Conformance.Fakes.Transport,
        transport_opts: [
          expect: %{
            method: :post,
            path: "/models/gemini-3.5-flash:countTokens",
            json: %{
              "generateContentRequest" => %{
                "model" => "models/gemini-3.5-flash",
                "contents" => [%{"role" => "user", "parts" => [%{"text" => "count me"}]}],
                "systemInstruction" => %{"parts" => [%{"text" => "be terse"}]}
              }
            }
          },
          body: %{"totalTokens" => 7}
        ]
      )

    messages = [BeamWeaver.Core.Message.system("be terse"), BeamWeaver.Core.Message.user("count me")]
    assert {:ok, 7} = ChatModel.count_tokens(model, messages)
  end

  test "token counting includes the model when generation options require a wrapped request" do
    model =
      ChatModel.new(
        model: "gemini-3.5-flash",
        api_key: "google-secret",
        max_output_tokens: 128,
        transport: BeamWeaver.TestSupport.Conformance.Fakes.Transport,
        transport_opts: [
          expect: %{
            path: "/models/gemini-3.5-flash:countTokens",
            json: %{
              "generateContentRequest" => %{
                "model" => "models/gemini-3.5-flash",
                "contents" => [%{"role" => "user", "parts" => [%{"text" => "count me"}]}],
                "generationConfig" => %{"maxOutputTokens" => 128}
              }
            }
          },
          body: %{"totalTokens" => 4}
        ]
      )

    assert {:ok, 4} = ChatModel.count_tokens(model, "count me")
  end

  defp with_config(group, values, fun) do
    BeamWeaver.TestSupport.ConfigHelper.put_config(group, values)
    fun.()
  end

  test "Gemini Helium resolves as a Gemini 4 model with five thinking levels" do
    model = Models.init_chat_model!("google:gemini-helium")
    profile = model.profile

    assert profile.release_date == "2026-12-18"
    assert profile.max_context_tokens == 1_048_576
    assert profile.reasoning_effort_default == :high
    assert profile.reasoning_effort_levels == [:minimal, :low, :medium, :high, :xhigh]
    assert profile.extra.long_decode == :automatic_continuation
    assert profile.extra.non_streaming_output_limit == 65_536
    assert profile.extra.free_tier
    assert profile.extra.explicit_caching == false
    assert profile.extra.pdf_default_content_layers == [:page_image]

    assert %{
             input_price_per_mtok: 1.5,
             cached_input_price_per_mtok: 0.075,
             output_price_per_mtok: 7.5,
             batch_input_price_per_mtok: 0.75,
             flex_output_price_per_mtok: 3.75,
             priority_input_price_per_mtok: 2.7,
             priority_cached_input_price_per_mtok: 0.135,
             priority_output_price_per_mtok: 13.5
           } = profile.extra

    for level <- [:minimal, :xhigh] do
      assert {:ok, %{"generationConfig" => %{"thinkingConfig" => %{"thinkingLevel" => ^level}}}} =
               ChatModel.request_body(model, [Message.user("hi")], thinking_level: level)
    end

    # The other Gemini 4 models still reject minimal thinking.
    for id <- ["gemini-4-carbon", "gemini-4-neon", "gemini-4-hydrogen"] do
      assert {:error, %{type: :unsupported_model_param}} =
               ChatModel.request_body(Models.init_chat_model!("google:" <> id), [Message.user("hi")],
                 thinking_level: :minimal
               )
    end

    assert {:error, %{type: :unsupported_model_param}} =
             ChatModel.request_body(model, [Message.user("hi")], temperature: 0.2)
  end

  test "Gemini 4 Carbon bills its regular rates and keeps the introductory rates as history" do
    {:ok, carbon} = Models.ProfileRegistry.fetch(:google, "gemini-4-carbon")

    assert %{
             input_price_per_mtok: 4.0,
             cached_input_price_per_mtok: 0.2,
             output_price_per_mtok: 20.0,
             batch_input_price_per_mtok: 2.0,
             batch_cached_input_price_per_mtok: 0.1,
             batch_output_price_per_mtok: 10.0,
             priority_input_price_per_mtok: 7.2,
             priority_cached_input_price_per_mtok: 0.36,
             priority_output_price_per_mtok: 36.0
           } = carbon.extra

    usage = %{input_tokens: 1_000_000, output_tokens: 100_000}
    cost = &BeamWeaver.Models.UsageCost.calculate(carbon, usage, &1).total_cost

    assert_in_delta cost.([]), 6.0, 1.0e-9
    assert_in_delta cost.(at: ~U[2026-11-20 00:00:00Z]), 3.0, 1.0e-9
    assert_in_delta cost.(at: ~U[2026-12-01 00:00:00Z]), 6.0, 1.0e-9

    assert carbon.extra.scheduled_cache_write_pricing.effective_at == "2027-01-12"
    assert carbon.extra.scheduled_cache_write_pricing.input_price_multiplier == 1.25
  end

  test "cache_control: :off keeps a request out of the implicit cache" do
    model = Models.init_chat_model!("google:gemini-helium")

    for value <- [:off, "OFF", %{mode: :off}] do
      assert {:ok, %{"cacheControl" => %{"mode" => "OFF"}}} =
               ChatModel.request_body(model, [Message.user("hi")], cache_control: value)
    end

    assert {:ok, body} = ChatModel.request_body(model, [Message.user("hi")])
    refute Map.has_key?(body, "cacheControl")

    assert {:error, %{type: :unsupported_model_param, details: %{params: [:cache_control]}}} =
             ChatModel.request_body(model, [Message.user("hi")], cache_control: :on)

    flash = Models.init_chat_model!("google:gemini-3.8-flash", cache_control: :off)
    assert {:ok, %{"cacheControl" => %{"mode" => "OFF"}}} = ChatModel.request_body(flash, [Message.user("hi")])
  end

  test "media parts carry processing mode and slicing options from block metadata" do
    alias BeamWeaver.Core.ContentBlock
    model = Models.init_chat_model!("google:gemini-helium")
    uri = "https://generativelanguage.googleapis.com/v1beta/files/example"

    video = ContentBlock.video(file_id: uri, mime_type: "video/mp4", metadata: %{media_processing: :auto})

    clip =
      ContentBlock.video(
        file_id: uri,
        mime_type: "video/mp4",
        metadata: %{media_processing: :static, video_metadata: %{start_offset: "10s", end_offset: "40s", fps: 2}}
      )

    pdf =
      ContentBlock.file(
        file_id: uri,
        mime_type: "application/pdf",
        metadata: %{
          document_metadata: %{start_page: 3, end_page: 7, content_layers: ["PAGE_IMAGE", "PAGE_TEXT"]},
          media_resolution: %{level: "MEDIA_RESOLUTION_HIGH"}
        }
      )

    plain = ContentBlock.video(file_id: uri, mime_type: "video/mp4")

    assert {:ok, %{"contents" => [%{"parts" => [auto, sliced, document, untouched]}]}} =
             ChatModel.request_body(model, [Message.user([video, clip, pdf, plain])])

    file = %{"fileUri" => uri, "mimeType" => "video/mp4"}
    assert auto == %{"fileData" => file, "mediaProcessing" => "AUTO"}

    assert sliced == %{
             "fileData" => file,
             "mediaProcessing" => "STATIC",
             "videoMetadata" => %{"startOffset" => "10s", "endOffset" => "40s", "fps" => 2}
           }

    assert document == %{
             "fileData" => %{"fileUri" => uri, "mimeType" => "application/pdf"},
             "documentMetadata" => %{"startPage" => 3, "endPage" => 7, "contentLayers" => ["PAGE_IMAGE", "PAGE_TEXT"]},
             "mediaResolution" => %{"level" => "MEDIA_RESOLUTION_HIGH"}
           }

    assert untouched == %{"fileData" => file}

    tool_video = ContentBlock.video(file_id: uri, mime_type: "video/mp4", metadata: %{media_processing: :auto})
    tool = Message.tool(["Here it is.", tool_video], name: "find_media", tool_call_id: "call-1")
    assert {:ok, body} = ChatModel.request_body(model, [tool])

    assert [%{"parts" => [%{"functionResponse" => %{"parts" => [%{"mediaProcessing" => "AUTO"}]}}]}] =
             body["contents"]
  end

  test "Gemini lifecycle entries follow the deprecations page" do
    fetch = &Models.ProfileRegistry.fetch(:google, &1)

    assert {:error, %{details: %{reroutes_on: "2026-12-15", replacement: "gemini-4-carbon"}}} = fetch.("gemini-4-argon")
    assert {:error, %{details: %{reroutes_on: "2026-12-01"}}} = fetch.("gemini-2.5-pro")

    for id <- ["gemini-3.1-flash-tts-preview", "gemini-2.5-flash-preview-tts", "gemini-2.5-pro-preview-tts"] do
      assert {:error, %{details: %{shutdown_date: "2027-01-30", replacement: "gemini-3.8-flash-tts"}}} = fetch.(id)
    end

    assert {:error, %{details: %{shutdown_date: "2027-03-31", replacement: "gemini-live-1"}}} =
             fetch.("gemini-2.5-flash-native-audio-preview-12-2025")

    assert {:error, %{details: %{shutdown_date: nil, replacement: "gemini-live-1"}}} =
             fetch.("gemini-3.1-flash-live-preview")

    assert {:error, %{details: %{replacement: "gemini-3.5-flash-lite"}}} = fetch.("gemini-2.5-flash-preview-09-2025")
    assert {:error, %{details: %{replacement: "gemini-nano-banana-3"}}} = fetch.("gemini-3.1-flash-image-preview")

    assert {:ok, lite} = fetch.("gemini-3.5-flash-lite")
    assert lite.extra.batch_cached_input_price_per_mtok == 0.015
    assert lite.extra.flex_cached_input_price_per_mtok == 0.02

    assert {:ok, flash} = fetch.("gemini-3.8-flash")
    assert flash.extra.regular_priority_input_price_per_mtok == 2.7
    assert flash.extra.regular_context_cache_storage_price_per_mtok_hour == 1.0
  end

  test "a reply that navigated a video goes back with its tool parts unchanged" do
    model = Models.init_chat_model!("google:gemini-helium")

    parts = [
      %{"thought" => true, "text" => "Inspecting the transcript..."},
      %{"thoughtSignature" => "sig_A", "toolCall" => %{"toolType" => "MEDIA_PROCESSING", "id" => "t1"}},
      %{"thoughtSignature" => "sig_B", "toolResponse" => %{"toolType" => "MEDIA_PROCESSING", "id" => "t1"}},
      %{"text" => "The lecture makes three arguments.", "thoughtSignature" => "sig_C"}
    ]

    response = %{
      "responseId" => "resp-1",
      "modelVersion" => "gemini-helium",
      "candidates" => [%{"content" => %{"role" => "model", "parts" => parts}, "finishReason" => "STOP"}]
    }

    assert {:ok, reply} = BeamWeaver.Google.Messages.response_to_message(response)
    assert [%{name: "MEDIA_PROCESSING", id: "t1", thought_signature: "sig_A"}] = reply.server_tool_calls
    assert [%{id: "t1", thought_signature: "sig_B"}] = reply.server_tool_results

    history = [Message.user("What does the lecture argue?"), reply, Message.user("And the second argument?")]
    assert {:ok, %{"contents" => [_question, model_turn, _next]}} = ChatModel.request_body(model, history)
    assert model_turn == %{"role" => "model", "parts" => parts}

    # A reply whose content changed since is rebuilt from that content.
    redacted = %{reply | content: "The lecture makes [redacted] arguments."}

    assert {:ok, %{"contents" => [_, rebuilt, _]}} =
             ChatModel.request_body(model, [hd(history), redacted, List.last(history)])

    assert rebuilt["parts"] == [%{"text" => "The lecture makes [redacted] arguments."}]

    # A reply without server tool parts keeps its usual encoding.
    plain = %{
      response
      | "candidates" => [%{"content" => %{"parts" => [%{"text" => "Three."}]}, "finishReason" => "STOP"}]
    }

    assert {:ok, plain_reply} = BeamWeaver.Google.Messages.response_to_message(plain)

    assert {:ok, %{"contents" => [_, %{"parts" => [%{"text" => "Three."}]}]}} =
             ChatModel.request_body(model, [hd(history), plain_reply])
  end

  test "Gemini 4 cache writes are estimated from January 12, 2027" do
    alias BeamWeaver.Models.UsageCost
    {:ok, helium} = Models.ProfileRegistry.fetch(:google, "gemini-helium")
    usage = %{input_tokens: 10_000, output_tokens: 1_000, input_token_details: %{cache_read: 2_000}}

    # 8,000 uncached at $1.50, 2,000 cached at $0.075, 1,000 out at $7.50, per million.
    standard = (8_000 * 1.5 + 2_000 * 0.075 + 1_000 * 7.5) / 1_000_000
    written = (8_000 * 1.875 + 2_000 * 0.075 + 1_000 * 7.5) / 1_000_000

    assert_in_delta UsageCost.calculate(helium, usage).total_cost, standard, 1.0e-12
    assert_in_delta UsageCost.calculate(helium, usage, at: ~U[2027-01-11 23:59:59Z]).total_cost, standard, 1.0e-12

    paid = UsageCost.calculate(helium, usage, at: ~U[2027-01-12 00:00:00Z])
    assert_in_delta paid.total_cost, written, 1.0e-12
    assert_in_delta paid.input_cost_details.cache_write_5m_tokens, 8_000 * 1.875 / 1_000_000, 1.0e-12
    assert paid.input_cost_details.uncached == 0.0

    after_start = [at: ~U[2027-02-01 00:00:00Z]]

    assert_in_delta UsageCost.calculate(helium, usage, after_start ++ [cache_writes: false]).total_cost,
                    standard,
                    1.0e-12

    batch = Map.put(usage, :service_tier, "BATCH")
    assert_in_delta UsageCost.calculate(helium, batch, after_start).total_cost, standard, 1.0e-12

    short = %{input_tokens: 4_095, output_tokens: 10}

    assert_in_delta UsageCost.calculate(helium, short, after_start).total_cost,
                    (4_095 * 1.5 + 10 * 7.5) / 1_000_000,
                    1.0e-12

    {:ok, carbon} = Models.ProfileRegistry.fetch(:google, "gemini-4-carbon")
    carbon_cost = UsageCost.calculate(carbon, %{input_tokens: 1_000_000, output_tokens: 0}, after_start)
    assert_in_delta carbon_cost.total_cost, 5.0, 1.0e-9

    # Gemini 3 models keep free implicit caching.
    {:ok, flash} = Models.ProfileRegistry.fetch(:google, "gemini-3.8-flash")

    assert_in_delta UsageCost.calculate(flash, %{input_tokens: 1_000_000, output_tokens: 0}, after_start).total_cost,
                    1.5,
                    1.0e-9
  end
end
