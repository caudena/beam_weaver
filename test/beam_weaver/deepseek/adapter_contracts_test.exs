defmodule BeamWeaver.DeepSeek.AdapterContractsTest do
  use ExUnit.Case, async: true

  alias BeamWeaver.Core.ContentBlock
  alias BeamWeaver.Core.Message
  alias BeamWeaver.Core.Tool
  alias BeamWeaver.DeepSeek.ChatModel
  alias BeamWeaver.DeepSeek.ResponsesModel
  alias BeamWeaver.Models
  alias BeamWeaver.Models.ProfileRegistry
  alias BeamWeaver.Stream.Envelope
  alias BeamWeaver.Stream.Events

  defmodule StreamTransport do
    @behaviour BeamWeaver.Transport
    def request(_request, _opts), do: raise("expected native streaming")

    def stream_reduce(request, opts, acc, reducer) do
      chunks = Keyword.fetch!(opts, :handler).(request.json)
      acc = Enum.reduce(chunks, acc, fn chunk, acc -> reducer.(acc, chunk) end)
      {:ok, BeamWeaver.Transport.Response.new(status: 200, body: ""), acc}
    end
  end

  test "image URLs and uploaded image IDs retain native wire shapes" do
    id = "deepseek-flash"
    image = ContentBlock.image(url: "https://example.test/red.png", metadata: %{detail: "original"})
    message = Message.user([ContentBlock.text("Describe"), image])
    assert {:ok, chat} = ChatModel.request_body(ChatModel.new(model: id), [message])

    assert hd(chat["messages"])["content"] == [
             %{"type" => "text", "text" => "Describe"},
             %{
               "type" => "image_url",
               "image_url" => %{"url" => "https://example.test/red.png", "detail" => "original"}
             }
           ]

    assert {:ok, responses} = ResponsesModel.request_body(ResponsesModel.new(model: id), [message])
    assert List.last(hd(responses["input"])["content"])["image_url"] == "https://example.test/red.png"

    file_message = Message.user([ContentBlock.image(file_id: "file-api-example")])
    assert {:ok, chat} = ChatModel.request_body(ChatModel.new(model: id), [file_message])
    assert hd(chat["messages"])["content"] == [%{"type" => "file", "file_id" => "file-api-example"}]
    assert {:ok, responses} = ResponsesModel.request_body(ResponsesModel.new(model: id), [file_message])
    assert hd(responses["input"])["content"] == [%{"type" => "input_image", "file_id" => "file-api-example"}]
  end

  test "Responses allows system, developer and tool-output images and rejects unsupported roles and sources" do
    image = %{"type" => "input_image", "image_url" => "https://example.test/red.png"}
    model = ResponsesModel.new()

    for role <- ["user", "developer", "system"] do
      assert {:ok, _body} =
               ResponsesModel.request_body(model, [],
                 input_items: [%{"type" => "message", "role" => role, "content" => [image]}]
               )
    end

    for role <- ["assistant", %{}, 42, nil] do
      assert {:error, %{type: :invalid_request}} =
               ResponsesModel.request_body(model, [],
                 input_items: [%{"type" => "message", "role" => role, "content" => [image]}]
               )
    end

    call = %{
      "type" => "function_call",
      "id" => "fc_image",
      "call_id" => "call_image",
      "name" => "image",
      "arguments" => "{}"
    }

    output = %{"type" => "function_call_output", "call_id" => "call_image", "output" => [image]}
    assert {:ok, body} = ResponsesModel.request_body(model, [], input_items: [call, output])
    assert body["input"] == [call, output]

    for bad <- [Map.put(image, "file_id", "file-api-example"), Map.put(image, "detail", "invalid")] do
      assert {:error, %{type: :invalid_request}} =
               ResponsesModel.request_body(model, [],
                 input_items: [%{"type" => "message", "role" => "user", "content" => [bad]}]
               )
    end

    assert {:error, %{type: :invalid_request}} =
             ResponsesModel.request_body(model, [],
               input_items: [%{"type" => "message", "role" => "user", "content" => List.duplicate(image, 601)}]
             )

    assert {:error, %{type: :unsupported_feature}} =
             ResponsesModel.request_body(
               ResponsesModel.new(model: "deepseek-v4-pro"),
               [],
               input_items: [call, output]
             )
  end

  test "native image tool results keep correlation and media on both APIs" do
    for {model, provider_id} <- [{ChatModel.new(), "call_image"}, {ResponsesModel.new(), "fc_image"}] do
      call =
        BeamWeaver.Core.Messages.tool_call(
          id: "call_image",
          provider_id: provider_id,
          call_id: "call_image",
          name: "screenshot",
          args: %{}
        )

      image = ContentBlock.image(url: "https://example.test/red.png")

      messages = [
        Message.user("Describe the screenshot"),
        Message.assistant("", tool_calls: [call]),
        Message.tool([image], tool_call_id: "call_image")
      ]

      assert {:ok, body} = model.__struct__.request_body(model, messages)

      if match?(%ChatModel{}, model) do
        assert List.last(body["messages"])["tool_call_id"] == "call_image"

        assert List.last(body["messages"])["content"] == [
                 %{"type" => "image_url", "image_url" => %{"url" => "https://example.test/red.png"}}
               ]
      else
        assert List.last(body["input"])["call_id"] == "call_image"

        assert List.last(body["input"])["output"] == [
                 %{"type" => "input_image", "image_url" => "https://example.test/red.png"}
               ]
      end
    end
  end

  test "Chat supports automatic choices while thinking and accepts documented effort aliases" do
    for effort <- [:none, :minimal, :low, :medium, :high, :xhigh, :max, :ultra], choice <- [:none, :auto] do
      assert {:ok, body} =
               ChatModel.request_body(ChatModel.new(), [Message.user("hello")],
                 reasoning_effort: effort,
                 tool_choice: choice
               )

      assert body["reasoning_effort"] == Atom.to_string(effort)
    end

    name = String.duplicate("a", 128)
    tool = %{"type" => "function", "function" => %{"name" => name, "parameters" => %{"type" => "object"}}}

    assert {:ok, _body} =
             ChatModel.request_body(ChatModel.new(), [Message.user("hello")],
               reasoning_effort: :none,
               tools: [tool],
               tool_choice: :required
             )

    native_tool =
      Tool.from_function!(
        name: name,
        description: "Native tool",
        input_schema: %{"type" => "object"},
        handler: fn _, _ -> "ok" end
      )

    for model <- [ChatModel.new(), ResponsesModel.new()] do
      assert {:ok, _body} = model.__struct__.request_body(model, [Message.user("hello")], tools: [native_tool])
    end
  end

  test "Responses preserves returned opaque reasoning handles with or without plain content" do
    for content <- [nil, [%{"type" => "reasoning_text", "text" => "Need the tool result"}]] do
      reasoning = %{
        "type" => "reasoning",
        "id" => "rs_returned",
        "summary" => [],
        "encrypted_content" => "provider-opaque-handle"
      }

      reasoning = if content, do: Map.put(reasoning, "content", content), else: reasoning

      response = %{
        "id" => "response_returned",
        "model" => "deepseek-flash",
        "output" => [reasoning],
        "status" => "completed"
      }

      assert {:ok, message} = BeamWeaver.DeepSeek.Messages.responses_to_message(response)
      assert {:ok, body} = ResponsesModel.request_body(ResponsesModel.new(), [message])
      assert [replayed] = body["input"]
      assert replayed["encrypted_content"] == "provider-opaque-handle"
      assert replayed["content"] == content
      assert replayed["id"] == "rs_returned"
    end
  end

  test "a nil model id is reported as unsupported" do
    assert {:error, %BeamWeaver.Core.Error{type: :unsupported_model}} = ProfileRegistry.fetch(:deepseek, nil)
  end

  for api <- [:chat_completions, :responses] do
    @api api
    test "#{api} agent streams, executes a local tool, and replays full reasoning to its next request" do
      parent = self()

      handler = fn body ->
        send(parent, {:wire, body})
        history = body["messages"] || body["input"]
        followup? = Enum.any?(history, &(&1["role"] == "tool" or &1["type"] == "function_call_output"))
        stream_chunks(@api, followup?)
      end

      {:ok, model} =
        Models.init_chat_model("deepseek:deepseek-flash",
          api: @api,
          api_key: "fixture",
          transport: StreamTransport,
          transport_opts: [handler: handler]
        )

      tool =
        Tool.from_function!(
          name: "probe",
          description: "Return a value",
          input_schema: %{"type" => "object", "properties" => %{}},
          handler: fn _, _ ->
            send(parent, :tool_executed)
            "pong"
          end
        )

      {:ok, agent} = BeamWeaver.Agent.build(model: model, tools: [tool], model_opts: [stream: true])

      {:ok, stream} =
        BeamWeaver.Agent.stream_events(agent, %{messages: [Message.user("Use probe")]},
          live: true,
          stream_mode: :events
        )

      events = Enum.map(stream, fn %Envelope{event: event} -> event end)
      assert_received :tool_executed
      refute_received :tool_executed
      assert_received {:wire, first}
      assert_received {:wire, second}
      assert first["stream"]
      assert second["stream"]
      refute_received {:wire, _}

      if @api == :chat_completions do
        assistant = Enum.find(second["messages"], &(&1["role"] == "assistant"))
        assert assistant["reasoning_content"] == "think fully"
        assert hd(assistant["tool_calls"])["id"] == "call_probe"
      else
        reasoning = Enum.find(second["input"], &(&1["type"] == "reasoning"))
        assert reasoning["content"] == [%{"type" => "reasoning_text", "text" => "think fully"}]
        assert reasoning["encrypted_content"] == "opaque-reasoning-handle"
        call = Enum.find(second["input"], &(&1["type"] == "function_call"))
        assert call["id"] == "fc_probe"
        assert call["call_id"] == "call_probe"
      end

      messages =
        Enum.flat_map(events, fn
          %Events.Message{message: %Message{role: :assistant} = message} -> [message]
          _ -> []
        end)

      assert Enum.map(messages, &Message.text/1) == ["Checking.", "Done."]
      assert Enum.all?(messages, &(&1.response_metadata.provider == :deepseek))
      assert Enum.all?(messages, &(&1.usage_metadata.total_tokens == 12))

      assert Enum.flat_map(events, fn
               %Events.Token{text: text} -> [text]
               _ -> []
             end) == ["Checking.", "Done."]

      refute Enum.any?(events, &match?(%Events.Error{}, &1))
    end
  end

  defp stream_chunks(:chat_completions, followup?) do
    deltas =
      if followup?,
        do: [%{"content" => "Done."}],
        else: [
          %{"role" => "assistant", "reasoning_content" => "think "},
          %{"reasoning_content" => "fully"},
          %{"content" => "Checking."},
          %{
            "tool_calls" => [
              %{
                "index" => 0,
                "id" => "call_probe",
                "type" => "function",
                "function" => %{"name" => "probe", "arguments" => "{"}
              }
            ]
          },
          %{"tool_calls" => [%{"index" => 0, "function" => %{"arguments" => "}"}}]}
        ]

    events =
      Enum.map(deltas, &%{"choices" => [%{"index" => 0, "delta" => &1}]}) ++
        [
          %{
            "choices" => [
              %{"index" => 0, "delta" => %{}, "finish_reason" => if(followup?, do: "stop", else: "tool_calls")}
            ],
            "usage" => %{
              "prompt_tokens" => 8,
              "completion_tokens" => 4,
              "total_tokens" => 12,
              "prompt_cache_hit_tokens" => 2
            }
          }
        ]

    Enum.map(events, fn event ->
      "data: " <>
        BeamWeaver.JSON.encode!(
          Map.merge(event, %{"id" => if(followup?, do: "chat_2", else: "chat_1"), "model" => "deepseek-flash"})
        ) <> "\n\n"
    end) ++ ["data: [DONE]\n\n"]
  end

  defp stream_chunks(:responses, followup?) do
    text = if followup?, do: "Done.", else: "Checking."

    message = %{
      "type" => "message",
      "id" => "msg_1",
      "role" => "assistant",
      "content" => [%{"type" => "output_text", "text" => text}]
    }

    output =
      if followup?,
        do: [message],
        else: [
          %{
            "type" => "reasoning",
            "id" => "rs_1",
            "encrypted_content" => "opaque-reasoning-handle",
            "content" => [%{"type" => "reasoning_text", "text" => "think fully"}]
          },
          message,
          %{
            "type" => "function_call",
            "id" => "fc_probe",
            "call_id" => "call_probe",
            "name" => "probe",
            "arguments" => "{}"
          }
        ]

    events = [
      %{"type" => "response.output_text.delta", "item_id" => "msg_1", "delta" => text},
      %{
        "type" => "response.completed",
        "response" => %{
          "id" => if(followup?, do: "resp_2", else: "resp_1"),
          "model" => "deepseek-flash",
          "status" => "completed",
          "output" => output,
          "usage" => %{"input_tokens" => 8, "output_tokens" => 4, "total_tokens" => 12}
        }
      }
    ]

    Enum.map(events, &"event: #{&1["type"]}\ndata: #{BeamWeaver.JSON.encode!(&1)}\n\n")
  end

  test "hosted tool usage survives normalization and is billed from the end of the promotion" do
    raw = %{
      "model" => "deepseek-v4-pro",
      "status" => "completed",
      "output" => [],
      "usage" => %{
        "input_tokens" => 100,
        "output_tokens" => 10,
        "total_tokens" => 110,
        "server_tool_use" => %{"tool_search" => 2, "tool_fetch" => 1}
      }
    }

    cutoff = DateTime.to_unix(~U[2026-10-31 16:00:00Z])
    free_again = DateTime.to_unix(~U[2026-11-18 04:00:00Z])
    at = &BeamWeaver.DeepSeek.Messages.responses_to_message(Map.put(raw, "created_at", &1))
    assert {:ok, free} = at.(cutoff - 1)
    assert {:ok, paid} = at.(cutoff)
    assert {:ok, last_paid} = at.(free_again - 1)
    assert {:ok, unbilled} = at.(free_again)
    assert {:ok, undated} = BeamWeaver.DeepSeek.Messages.responses_to_message(raw)

    for message <- [free, paid, last_paid, unbilled, undated] do
      assert message.usage_metadata.server_tool_use == %{tool_search: 2, tool_fetch: 1}
    end

    # DeepSeek stopped billing hosted Search and Fetch on November 18, 2026.
    assert_in_delta last_paid.usage_metadata.tool_cost, 0.00225, 1.0e-12

    for message <- [unbilled, undated] do
      refute Map.has_key?(message.usage_metadata, :tool_cost)
      assert message.usage_metadata.total_cost == free.usage_metadata.total_cost
    end

    refute Map.has_key?(free.usage_metadata, :tool_cost)
    assert_in_delta paid.usage_metadata.tool_cost, 0.00225, 1.0e-12
    assert_in_delta paid.usage_metadata.total_cost - free.usage_metadata.total_cost, 0.00225, 1.0e-12
    assert paid.response_metadata.estimated_cost == paid.usage_metadata.total_cost
  end

  test "out-of-range provider timestamps do not discard an otherwise valid usage record" do
    raw = %{
      "model" => "deepseek-v4-pro",
      "status" => "completed",
      "created_at" => 999_999_999_999,
      "output" => [],
      "usage" => %{"input_tokens" => 100, "output_tokens" => 10, "total_tokens" => 110}
    }

    assert {:ok, message} = BeamWeaver.DeepSeek.Messages.responses_to_message(raw)
    assert message.usage_metadata.total_tokens == 110
    assert_in_delta message.usage_metadata.total_cost, 0.0000858, 1.0e-12
  end

  test "a Responses built-in tool given to DeepSeek Chat Completions is an unsupported feature" do
    assert {:error, %{type: :unsupported_feature, details: %{provider: :deepseek, tool_type: "web_search"}}} =
             ChatModel.request_body(ChatModel.new(), [Message.user("Hi")], tools: [%{"type" => "web_search"}])
  end

  test "DeepSeek's web tools are declared on both APIs and their calls go back with the next turn" do
    alias BeamWeaver.DeepSeek.Tools
    tools = [Tools.deepseek_web_search(), Tools.deepseek_read_url()]
    assert tools == [%{"type" => "deepseek_web_search"}, %{"type" => "deepseek_read_url"}]

    assert {:ok, %{"tools" => ^tools}} = ChatModel.request_body(ChatModel.new(), [Message.user("news?")], tools: tools)

    assert {:ok, %{"tools" => ^tools}} =
             ResponsesModel.request_body(ResponsesModel.new(), [Message.user("news?")], tools: tools)

    assert {:error, %{type: :unsupported_feature}} =
             ChatModel.request_body(ChatModel.new(), [Message.user("news?")], tools: [%{"type" => "web_search"}])

    calls = [
      %{
        "index" => 0,
        "calls" => [
          %{
            "index" => 0,
            "id" => "srvtoolu_1",
            "type" => "deepseek_web_search",
            "kind" => "search",
            "action" => %{"type" => "search", "queries" => ["beam news"]},
            "status" => "completed",
            "sources" => [%{"type" => "url", "url" => "https://example.test/a", "title" => "A"}]
          }
        ]
      }
    ]

    annotations = [
      %{
        "type" => "url_citation",
        "url_citation" => %{"url" => "https://example.test/a", "title" => "A", "start_index" => 0, "end_index" => 4}
      }
    ]

    raw = %{
      "id" => "chatcmpl-1",
      "model" => "deepseek-flash",
      "choices" => [
        %{
          "index" => 0,
          "finish_reason" => "stop",
          "message" => %{
            "role" => "assistant",
            "content" => "News.",
            "annotations" => annotations,
            "server_tool_calls" => calls,
            "title" => "Beam news"
          }
        }
      ],
      "usage" => %{
        "prompt_tokens" => 100,
        "completion_tokens" => 20,
        "total_tokens" => 120,
        "completion_tokens_details" => %{"reasoning_tokens" => 4, "safety_tokens" => 6},
        "server_tool_use" => %{"tool_search" => 1, "tool_image_search" => 2}
      }
    }

    assert {:ok, reply} = BeamWeaver.DeepSeek.Messages.chat_response_to_message(raw)
    assert reply.response_metadata.server_tool_calls == calls
    assert reply.response_metadata.annotations == annotations
    assert reply.response_metadata.title == "Beam news"
    assert reply.usage_metadata.server_tool_use == %{tool_search: 1, tool_image_search: 2}
    assert reply.usage_metadata.output_token_details == %{reasoning: 4, safety: 6}

    assert {:ok, %{"messages" => [_user, assistant, _next]}} =
             ChatModel.request_body(ChatModel.new(), [Message.user("news?"), reply, Message.user("more")], tools: tools)

    assert assistant["server_tool_calls"] == calls
  end

  test "safety_check and title are sent on both APIs" do
    for adapter <- [ChatModel, ResponsesModel] do
      model = adapter.new()

      assert {:ok, body} = adapter.request_body(model, [Message.user("hello")], safety_check: :high, title: true)
      assert body["safety_check"] == %{"level" => "high"}
      assert body["title"] == %{"enabled" => true}

      assert {:ok, plain} = adapter.request_body(model, [Message.user("hello")])
      refute Map.has_key?(plain, "safety_check")
      refute Map.has_key?(plain, "title")

      assert {:error, %{type: :invalid_request, details: %{param: :safety_check}}} =
               adapter.request_body(model, [Message.user("hello")], safety_check: :strict)
    end

    assert {:ok, titled} =
             BeamWeaver.DeepSeek.Messages.responses_to_message(%{
               "model" => "deepseek-flash",
               "status" => "completed",
               "title" => "Greeting",
               "output" => []
             })

    assert titled.response_metadata.title == "Greeting"
  end

  test "Flash takes an uploaded document on both APIs and images in system messages" do
    document = ContentBlock.file(file_id: "file-api-1")

    assert {:ok, %{"messages" => [%{"content" => [_text, %{"type" => "file", "file_id" => "file-api-1"}]}]}} =
             ChatModel.request_body(ChatModel.new(), [Message.user(["Summarize", document])])

    assert {:ok, %{"input" => [%{"content" => [_text, %{"type" => "input_file", "file_id" => "file-api-1"}]}]}} =
             ResponsesModel.request_body(ResponsesModel.new(), [Message.user(["Summarize", document])])

    inline = ContentBlock.file(data: "JVBERi0=", mime_type: "application/pdf")

    assert {:error, %{type: :unsupported_feature}} =
             ResponsesModel.request_body(ResponsesModel.new(), [Message.user(["Summarize", inline])])

    image = ContentBlock.image(url: "https://example.test/logo.png")

    assert {:ok, %{"messages" => [%{"role" => "system", "content" => [_, %{"type" => "image_url"}]}, _user]}} =
             ChatModel.request_body(ChatModel.new(), [Message.system(["Brand guide", image]), Message.user("hi")])
  end

  test "the DeepSeek catalog names the current Flash version and tool prices" do
    {:ok, flash} = ProfileRegistry.fetch(:deepseek, "deepseek-flash")
    assert flash.extra.model_version == "DeepSeek-V4.1-Flash-1214"
    assert flash.extra.integration_server_tools_free_from == "2026-11-18T04:00:00Z"
    assert flash.extra.tool_pricing.ocr.price_per_1000_pages == 0.225
    assert flash.extra.tool_pricing.speech_to_text.price_per_hour == 0.116
    assert :system in flash.extra.image_input_roles.chat_completions
  end

  test "a latest_reminder message keeps its role before the user message it belongs to" do
    reminder = BeamWeaver.DeepSeek.latest_reminder(~D[2026-11-11], location: "Singapore")
    assert reminder.content == "2026-11-11,Wednesday,Singapore,Web,English"

    assert BeamWeaver.DeepSeek.latest_reminder("2026-11-11", weekday: "星期三", language: "中文", platform: "App").content ==
             "2026-11-11,星期三,,App,中文"

    assert_raise ArgumentError, fn -> BeamWeaver.DeepSeek.latest_reminder("2026-11-11", language: "中文") end

    earlier = BeamWeaver.DeepSeek.latest_reminder(~D[2026-11-10])

    history = [
      earlier,
      Message.user("What is DeepSeek?"),
      Message.assistant("A model."),
      reminder,
      Message.user("News?")
    ]

    assert {:ok, %{"messages" => messages}} = ChatModel.request_body(ChatModel.new(), history)

    assert Enum.map(messages, & &1["role"]) == ["latest_reminder", "user", "assistant", "latest_reminder", "user"]

    assert Enum.at(messages, 3) == %{
             "role" => "latest_reminder",
             "content" => "2026-11-11,Wednesday,Singapore,Web,English"
           }

    assert {:error, %{type: :invalid_messages, details: %{feature: :latest_reminder}}} =
             ChatModel.request_body(ChatModel.new(), [Message.user("News?"), reminder])

    assert {:error, %{type: :unsupported_feature, details: %{feature: :latest_reminder}}} =
             ResponsesModel.request_body(ResponsesModel.new(), [reminder, Message.user("News?")])
  end

  test "a stream passes DeepSeek's web tool progress on and keeps its calls on the reply" do
    call = %{"index" => 0, "id" => "srvtoolu_1", "type" => "deepseek_web_search", "kind" => "search"}
    calls = [%{"index" => 0, "calls" => [Map.put(call, "status", "completed")]}]

    chunks = [
      %{"index" => 0, "delta" => %{"role" => "assistant"}},
      %{"index" => 0, "delta" => %{}, "server_tool_event" => %{"type" => "call_started", "step" => 0, "call" => call}},
      %{
        "index" => 0,
        "delta" => %{},
        "server_tool_event" => %{"type" => "call_completed", "step" => 0, "call" => call}
      },
      %{"index" => 0, "delta" => %{"content" => "News."}},
      %{
        "index" => 0,
        "delta" => %{"server_tool_calls" => calls, "title" => "Beam news"},
        "finish_reason" => "stop"
      }
    ]

    sse =
      Enum.map(chunks, fn choice ->
        "data: " <> BeamWeaver.JSON.encode!(%{id: "chatcmpl-1", model: "deepseek-flash", choices: [choice]}) <> "\n\n"
      end)

    model =
      ChatModel.new(
        api_key: "test-key",
        transport: StreamTransport,
        transport_opts: [handler: fn _body -> sse ++ ["data: [DONE]\n\n"] end]
      )

    assert {:ok, stream} =
             ChatModel.stream_typed_events(model, [Message.user("news?")],
               tools: [BeamWeaver.DeepSeek.Tools.deepseek_web_search()]
             )

    events = Enum.map(stream, & &1.event)

    assert for(%Events.Custom{payload: %{name: :server_tool_event, payload: event}} <- events, do: event["type"]) ==
             ["call_started", "call_completed"]

    assert [%Events.Message{message: reply}] = Enum.filter(events, &is_struct(&1, Events.Message))
    assert Message.text(reply) == "News."
    assert reply.response_metadata.server_tool_calls == calls
    assert reply.response_metadata.title == "Beam news"
  end
end
