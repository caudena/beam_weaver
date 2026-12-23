defmodule BeamWeaver.OpenAI.ClientVideoTest do
  use ExUnit.Case, async: true

  alias BeamWeaver.Core.Message
  alias BeamWeaver.OpenAI.ToolCalling

  defmodule ScriptedTransport do
    @behaviour BeamWeaver.Transport

    # Answers each request with the reply its handler picks for the request body.
    def request(request, opts) do
      body = Keyword.fetch!(opts, :handler).(request.json)
      {:ok, BeamWeaver.Transport.Response.new(status: 200, body: BeamWeaver.JSON.encode!(body))}
    end

    def stream_reduce(_request, _opts, _acc, _reducer), do: raise("expected a plain request")
  end

  test "an agent answers the model's client video reads with its video tools" do
    parent = self()

    tools =
      ToolCalling.client_video_tools(
        metadata: fn %{"video_id" => id}, _opts ->
          send(parent, {:metadata, id})
          %{duration_seconds: 12, width: 1920, height: 1080, source_fps: 30, has_audio: false}
        end,
        read: fn %{"video_id" => id, "start_seconds" => from, "end_seconds" => to}, _opts ->
          send(parent, {:read, id, from, to})
          %{frames: [%{timestamp_seconds: from, image_url: "data:image/jpeg;base64,AAAA"}]}
        end
      )

    calls = [
      %{
        "type" => "video_metadata_call",
        "id" => "vmc_1",
        "call_id" => "call_meta",
        "execution" => "client",
        "video_id" => "checkout"
      },
      %{
        "type" => "video_read_call",
        "id" => "vrc_1",
        "call_id" => "call_read",
        "execution" => "client",
        "status" => "completed",
        "video_id" => "checkout",
        "start_seconds" => 1,
        "end_seconds" => 3,
        "modalities" => ["frames"],
        "frames" => %{"fps" => 2}
      }
    ]

    answer = %{
      "type" => "message",
      "id" => "msg_1",
      "role" => "assistant",
      "content" => [%{"type" => "output_text", "text" => "The price changes at 0:01.", "annotations" => []}]
    }

    handler = fn body ->
      send(parent, {:request, body})
      outputs = Enum.filter(body["input"], &String.ends_with?(&1["type"] || "", "_call_output"))
      output = if outputs == [], do: calls, else: [answer]
      %{"id" => "resp_#{length(outputs)}", "object" => "response", "status" => "completed", "output" => output}
    end

    model =
      BeamWeaver.Models.init_chat_model!("openai:gpt-6.3-astra",
        api_key: "test-key",
        store: false,
        transport: ScriptedTransport,
        transport_opts: [handler: handler]
      )

    {:ok, agent} = BeamWeaver.Agent.build(model: model, tools: tools)

    reference = %{type: "input_video_reference", execution: "client", video_id: "checkout"}
    question = Message.user([reference, %{type: :text, text: "When does the price change?"}])

    assert {:ok, result} = BeamWeaver.Agent.invoke(agent, %{messages: [question]})
    assert Message.text(List.last(result.messages)) == "The price changes at 0:01."

    assert_received {:metadata, "checkout"}
    assert_received {:read, "checkout", 1, 3}

    assert_received {:request, first}
    assert first["tools"] == [%{"type" => "video_read", "execution" => "client"}]

    assert [%{"content" => [%{"type" => "input_video_reference", "video_id" => "checkout"}, _text]}] =
             first["input"]

    assert_received {:request, second}
    types = Enum.map(second["input"], & &1["type"])

    assert types == [
             "message",
             "video_metadata_call",
             "video_read_call",
             "video_metadata_call_output",
             "video_read_call_output"
           ]

    assert %{"call_id" => "call_read", "execution" => "client", "status" => "completed", "output" => output} =
             List.last(second["input"])

    assert output == %{"frames" => [%{"timestamp_seconds" => 1, "image_url" => "data:image/jpeg;base64,AAAA"}]}
    refute_received {:request, _third}
  end
end
