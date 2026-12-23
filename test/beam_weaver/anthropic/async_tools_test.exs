defmodule BeamWeaver.Anthropic.AsyncToolsTest do
  use ExUnit.Case, async: true

  alias BeamWeaver.Anthropic.ChatModel
  alias BeamWeaver.Anthropic.Tools
  alias BeamWeaver.Core.ContentBlock
  alias BeamWeaver.Core.Message
  alias BeamWeaver.Core.Messages.ToolCall
  alias BeamWeaver.Models.ProfileRegistry

  @lookup %{name: "run_tests", description: "Runs the tests.", input_schema: %{"type" => "object"}}

  defp conversation(tool_message) do
    [
      Message.user("Run the tests"),
      Message.assistant("", tool_calls: [%ToolCall{id: "toolu_01", name: "run_tests", args: %{}}]),
      tool_message
    ]
  end

  test "wait/1 builds the wait tool declaration" do
    assert Tools.wait() == %{"type" => "wait_20261101", "name" => "wait"}

    assert Tools.wait(max_wait_seconds: 600) ==
             %{"type" => "wait_20261101", "name" => "wait", "max_wait_seconds" => 600}
  end

  test "a running tool message sends status and no is_error" do
    model = ChatModel.new(model: "claude-opus-5-5")
    running = Message.tool("Started job 12.", tool_call_id: "toolu_01", status: :running)

    assert {:ok, body} = ChatModel.request_body(model, conversation(running), tools: [@lookup, Tools.wait()])

    assert [%{"type" => "tool_result", "tool_use_id" => "toolu_01", "status" => "running"} = result] =
             List.last(body["messages"])["content"]

    refute Map.has_key?(result, "is_error")
    assert Enum.any?(body["tools"], &(&1["type"] == "wait_20261101"))
    refute Map.has_key?(body, "betas")
  end

  test "finished and failed tool messages keep is_error" do
    model = ChatModel.new(model: "claude-opus-5-5")

    for {status, error?} <- [{nil, false}, {:error, true}, {:failed, true}] do
      message = Message.tool("done", tool_call_id: "toolu_01", status: status)
      assert {:ok, body} = ChatModel.request_body(model, conversation(message), tools: [@lookup])
      assert [%{"is_error" => ^error?} = result] = List.last(body["messages"])["content"]
      refute Map.has_key?(result, "status")
    end
  end

  test "a running tool result block sends status" do
    model = ChatModel.new(model: "claude-sonnet-5-5")

    block = %ContentBlock.ToolResult{
      tool_call_id: "toolu_01",
      content: "Started job 12.",
      metadata: %{status: :running, is_error: false}
    }

    message = Message.user([block])

    assert {:ok, body} = ChatModel.request_body(model, conversation(message), tools: [@lookup, Tools.wait()])
    assert [%{"status" => "running"} = result] = List.last(body["messages"])["content"]
    refute Map.has_key?(result, "is_error")
  end

  test "a running result needs the wait tool" do
    model = ChatModel.new(model: "claude-opus-5-5")
    running = Message.tool("Started job 12.", tool_call_id: "toolu_01", status: :running)

    assert {:error, error} = ChatModel.request_body(model, conversation(running), tools: [@lookup])
    assert error.type == :invalid_message
    assert error.details.requirement == :wait_tool
  end

  test "a running result cannot be compacted on demand" do
    model = ChatModel.new(model: "claude-opus-5-5")
    running = Message.tool("Started job 12.", tool_call_id: "toolu_01", status: :running)

    assert {:error, error} =
             ChatModel.request_body(model, conversation(running),
               tools: [@lookup, Tools.wait()],
               compaction: %{type: :summarize}
             )

    assert error.details.params == [:compaction, :tools]
  end

  test "models without async tools reject the wait tool and running results" do
    running = Message.tool("Started job 12.", tool_call_id: "toolu_01", status: :running)

    for id <- ["claude-opus-4-7", "claude-opus-4-6", "claude-sonnet-4-6", "claude-haiku-4-5"] do
      model = ChatModel.new(model: id)

      assert {:error, error} = ChatModel.request_body(model, [Message.user("hi")], tools: [@lookup, Tools.wait()])
      assert error.type == :unsupported_feature
      assert error.details.feature == :async_tools

      assert {:error, %{type: :unsupported_feature}} =
               ChatModel.request_body(model, conversation(running), tools: [@lookup, Tools.wait()])
    end
  end

  test "the catalog lists the models that take async tools" do
    supported =
      for profile <- ProfileRegistry.profiles(:anthropic), profile.extra.async_tools, do: profile.id

    assert Enum.sort(supported) ==
             ~w(claude-fable-5 claude-fable-5-1 claude-fable-5-2 claude-haiku-5-5 claude-mythos-5
                claude-mythos-5-1 claude-mythos-5-2 claude-opus-4-8 claude-opus-5 claude-opus-5-5
                claude-opus-5-6 claude-sonnet-5 claude-sonnet-5-5 claude-sonnet-5-6)
  end
end
