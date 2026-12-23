defmodule BeamWeaver.OpenAI.ToolCalling do
  @moduledoc """
  Builders for OpenAI Responses API tool declarations.
  """

  alias BeamWeaver.Core.Message
  alias BeamWeaver.Core.Messages, as: CoreMessages
  alias BeamWeaver.Core.Tool
  alias BeamWeaver.OpenAI.Messages
  alias BeamWeaver.Tool.Renderer

  @doc """
  Converts BeamWeaver tools, OpenAI tool maps, and built-in tool declarations.
  """
  @spec to_openai_tools([term()]) :: [map()]
  def to_openai_tools(tools) when is_list(tools) do
    # Tools that stand for one native tool, as the two client video tools do,
    # declare it once. Any other repeated declaration is sent as given.
    {declarations, _native} =
      Enum.flat_map_reduce(tools, MapSet.new(), fn tool, native ->
        declaration = to_openai_tool(tool)

        cond do
          not native_tool?(tool) -> {[declaration], native}
          MapSet.member?(native, declaration) -> {[], native}
          true -> {[declaration], MapSet.put(native, declaration)}
        end
      end)

    declarations
  end

  defp native_tool?(%Tool{metadata: %{openai_tool: %{}}}), do: true
  defp native_tool?(_tool), do: false

  @doc """
  Converts one tool declaration into the OpenAI request shape.
  """
  @spec to_openai_tool(term()) :: map()
  # A tool that stands for a native OpenAI tool the application executes
  # carries that tool's declaration.
  def to_openai_tool(%Tool{metadata: %{openai_tool: %{} = declaration}}),
    do: BeamWeaver.MapShape.stringify_keys(declaration)

  def to_openai_tool(tool) when is_atom(tool) or is_struct(tool), do: Messages.tool_to_openai(tool)

  def to_openai_tool(tool) when is_map(tool) do
    tool
    |> BeamWeaver.MapShape.stringify_keys()
    |> normalize_tool_map()
  end

  @doc """
  Builds an OpenAI function tool declaration from a BeamWeaver tool.
  """
  @spec function(term(), keyword()) :: map()
  def function(tool, opts \\ []) do
    if beamweaver_tool?(tool) do
      {render_opts, merge_opts} = Keyword.split(opts, [:strict])

      tool
      |> Renderer.openai_tool!(render_opts)
      |> merge_options(merge_opts)
    else
      tool
      |> Messages.tool_to_openai()
      |> merge_options(opts)
    end
  end

  @doc """
  Builds a web search tool declaration.
  """
  @spec web_search(keyword()) :: map()
  def web_search(opts \\ []) do
    {type, opts} = Keyword.pop(opts, :type, "web_search_preview")
    build(type, opts)
  end

  @doc """
  Builds a file search tool declaration.
  """
  @spec file_search([String.t()] | String.t(), keyword()) :: map()
  def file_search(vector_store_ids, opts \\ []) do
    "file_search"
    |> build(opts)
    |> Map.put("vector_store_ids", List.wrap(vector_store_ids))
  end

  @doc """
  Builds a code interpreter tool declaration.
  """
  @spec code_interpreter(term(), keyword()) :: map()
  def code_interpreter(container \\ %{"type" => "auto"}, opts \\ []) do
    "code_interpreter"
    |> build(opts)
    |> Map.put("container", BeamWeaver.MapShape.normalize_value(container))
  end

  @doc """
  Builds an image generation tool declaration.
  """
  @spec image_generation(keyword()) :: map()
  def image_generation(opts \\ []) do
    build("image_generation", opts)
  end

  @doc """
  Builds a remote MCP tool declaration.
  """
  @spec mcp(String.t(), String.t(), keyword()) :: map()
  def mcp(server_label, server_url, opts \\ [])
      when is_binary(server_label) and is_binary(server_url) do
    "mcp"
    |> build(opts)
    |> Map.put("server_label", server_label)
    |> Map.put("server_url", server_url)
  end

  @doc """
  Builds a custom client-tool declaration; no action executor is supplied.
  """
  @spec custom(String.t(), keyword()) :: map()
  def custom(name, opts \\ []) when is_binary(name) do
    "custom"
    |> build(opts)
    |> Map.put("name", name)
  end

  @doc """
  Builds the hosted clock tool that persistent reasoning needs.

  Send it with `reasoning: %{experimental: %{persistent: %{deadline: "24h"}}}`
  and no reasoning effort. The clock needs no tool result.
  """
  @spec clock(keyword()) :: map()
  def clock(opts \\ []) do
    build("clock", opts)
  end

  @doc """
  Builds the video understanding tool.

  `execution:` is `:server` (the default) for videos uploaded to OpenAI, or
  `:client` when the application reads the frames and audio the model asks
  for. Each `input_video_reference` part of the request names the same mode.
  """
  @spec video_read(keyword()) :: map()
  def video_read(opts \\ []) do
    build("video_read", Keyword.put_new(opts, :execution, "server"))
  end

  @doc """
  Builds the two tools an agent needs to read video in your application.

  They declare `video_read` in client execution, so the model asks your
  application for what it wants to see instead of reading an uploaded file.
  Reference each video in a user message with
  `%{type: "input_video_reference", execution: "client", video_id: "checkout"}`.

  `metadata:` is called with `%{"video_id" => id}` and returns the video's
  `duration_seconds`, `width`, `height`, `source_fps` and `has_audio`.
  `read:` is called with the request (`"video_id"`, `"start_seconds"`,
  `"end_seconds"`, `"modalities"`, `"frames"` and `"compression"`) and returns
  `%{frames: [%{timestamp_seconds: seconds, image_url: data_url}], audio:
  %{start_seconds: seconds, audio_url: data_url}}` with the modalities asked
  for. Return a string to say why the media is unavailable.

  Both functions take the arguments and the tool options and return the
  result or `{:ok, result}`.
  """
  @spec client_video_tools(keyword()) :: [Tool.t()]
  def client_video_tools(opts) when is_list(opts) do
    declaration = video_read(execution: "client")

    for {name, key, description, properties, required} <- [
          {"video_read", :read, "Returns the frames and audio of a time range of a video.",
           %{
             "video_id" => %{"type" => "string"},
             "start_seconds" => %{"type" => "number"},
             "end_seconds" => %{"type" => "number"},
             "modalities" => %{"type" => "array", "items" => %{"type" => "string"}},
             "frames" => %{"type" => "object"},
             "compression" => %{"type" => "number"}
           }, ["video_id", "start_seconds", "end_seconds"]},
          {"video_metadata", :metadata, "Returns the duration, size, frame rate and audio flag of a video.",
           %{"video_id" => %{"type" => "string"}}, ["video_id"]}
        ] do
      handler = Keyword.fetch!(opts, key)

      Tool.from_function!(
        name: name,
        description: description,
        input_schema: %{"type" => "object", "properties" => properties, "required" => required},
        handler: handler,
        metadata: %{openai_tool: declaration}
      )
    end
  end

  @doc """
  Builds a tool search declaration.
  """
  @spec tool_search(keyword()) :: map()
  def tool_search(opts \\ []) do
    build("tool_search", opts)
  end

  @doc """
  Builds an apply_patch client-tool declaration. The application must execute patches and return results.
  """
  @spec apply_patch(keyword()) :: map()
  def apply_patch(opts \\ []) do
    build("apply_patch", opts)
  end

  @doc """
  Builds native BeamWeaver few-shot messages for examples that include tool calls.

  This mirrors the behavior expected by OpenAI tool-calling examples while keeping
  the public value shape native: assistant messages carry `%Message{tool_calls: ...}`
  and tool outputs are normal tool-role messages.
  """
  @spec example_messages(String.t(), [term()], keyword()) :: [Message.t()]
  def example_messages(input, tool_calls, opts \\ [])
      when is_binary(input) and is_list(tool_calls) do
    calls =
      tool_calls
      |> Enum.with_index()
      |> Enum.map(fn {call, index} -> example_tool_call(call, index, opts) end)

    outputs =
      case Keyword.fetch(opts, :tool_outputs) do
        {:ok, outputs} -> List.wrap(outputs)
        :error -> List.duplicate("You have correctly called this tool.", length(calls))
      end

    messages =
      [Message.user(input), Message.assistant("", tool_calls: calls)] ++
        for {output, call} <- Enum.zip(outputs, calls), do: Message.tool(output, tool_call_id: call.id, name: call.name)

    case Keyword.get(opts, :ai_response) do
      response when is_binary(response) and response != "" ->
        messages ++ [Message.assistant(response)]

      _missing ->
        messages
    end
  end

  @doc false
  def build(type, opts) do
    opts
    |> BeamWeaver.MapShape.stringify_entries()
    |> Map.put("type", type)
  end

  defp merge_options(tool, opts) do
    Map.merge(tool, BeamWeaver.MapShape.stringify_entries(opts))
  end

  defp beamweaver_tool?(%Tool{}), do: true
  defp beamweaver_tool?(%{__struct__: module}), do: Tool.implemented_by?(module)
  defp beamweaver_tool?(module) when is_atom(module), do: Tool.implemented_by?(module)
  defp beamweaver_tool?(_tool), do: false

  defp normalize_tool_map(%{"type" => "function", "function" => function} = tool)
       when is_map(function) do
    tool
    |> Map.delete("function")
    |> Map.merge(BeamWeaver.MapShape.stringify_keys(function))
  end

  defp normalize_tool_map(tool), do: tool

  defp example_tool_call(call, index, opts) do
    {name, args} = example_call_name_and_args(call)

    CoreMessages.tool_call(
      id: example_call_id(index, opts),
      name: name,
      args: BeamWeaver.MapShape.normalize_value(args)
    )
  end

  defp example_call_name_and_args({name, args}) when is_atom(name) or is_binary(name),
    do: {to_string(name), args}

  defp example_call_name_and_args(%{__struct__: module} = call) do
    {module |> Module.split() |> List.last(), call |> Map.from_struct() |> BeamWeaver.MapShape.reject_nil_values()}
  end

  defp example_call_name_and_args(call) when is_map(call) do
    call = BeamWeaver.MapShape.stringify_keys(call)
    name = call["name"] || call["tool"] || call["type"]
    args = call["args"] || call["arguments"] || call["input"] || call["parameters"] || %{}

    {to_string(name), args}
  end

  defp example_call_name_and_args(call), do: {call |> inspect() |> String.slice(0, 64), %{}}

  defp example_call_id(index, opts) do
    opts
    |> Keyword.get(:ids, [])
    |> Enum.at(index)
    |> case do
      nil -> "call_" <> Integer.to_string(System.unique_integer([:positive, :monotonic]), 36)
      id -> to_string(id)
    end
  end
end
