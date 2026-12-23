defmodule BeamWeaver.SubQ.ChatModel do
  @moduledoc "SubQ Savant on the stateless Chat Completions API."

  use BeamWeaver.Provider.RedactedInspect

  alias BeamWeaver.Core.Error
  alias BeamWeaver.Models.InvocationMetadata
  alias BeamWeaver.OpenAI.{ChatCompletions, Client}
  alias BeamWeaver.OpenAI.ChatCompletions.Options.Body
  alias BeamWeaver.OpenAI.ChatModel.TokenCounter
  alias BeamWeaver.Provider.{ChatCompletionsWire, OpenAICompatibleClient, StructuredOutput}
  alias BeamWeaver.SubQ.Provider

  @decoder %{provider: :subq, provider_name: "SubQ", header_fields: [request_id: "x-request-id"]}
  defstruct model: Provider.default_model(:chat),
            endpoint: "https://api.subq.ai/v1/chat/completions",
            api_key: nil,
            default_headers: [],
            extra_body: %{},
            max_tokens: nil,
            max_output_tokens: nil,
            max_completion_tokens: nil,
            reasoning_effort: nil,
            temperature: nil,
            seed: nil,
            top_p: nil,
            presence_penalty: nil,
            frequency_penalty: nil,
            metadata: nil,
            prompt_cache_key: nil,
            stream_usage: true,
            streaming: false,
            include_response_headers: false,
            tokenizer: nil,
            profile: nil,
            param_policy: nil,
            transport: nil,
            transport_opts: [],
            timeout: 60_000

  @type t :: %__MODULE__{}
  use BeamWeaver.Provider.ChatModel, stream_source: :subq_chat_completions

  def new(opts \\ []) do
    struct!(__MODULE__, BeamWeaver.SubQ.model_options(opts, :chat, "chat/completions"))
  end

  @impl true
  def request_body(model, messages, opts \\ []) do
    with {:ok, body} <- Body.to_body(model, messages, opts),
         :ok <- Provider.check_model(body["model"], :chat),
         :ok <- validate(body) do
      {cap, body} = Map.pop(body, "max_completion_tokens")

      {:ok,
       body
       |> BeamWeaver.MapShape.put_optional("max_tokens", cap)
       |> replay_reasoning(messages)
       |> ChatCompletionsWire.put_stream_usage(model, opts)}
    end
  end

  # Savant returns its reasoning as an opaque encrypted string. Each assistant
  # turn goes back with the string it came with, unchanged, so the model keeps
  # its earlier reasoning.
  defp replay_reasoning(%{"messages" => wire} = body, messages) when is_list(messages) do
    tokens =
      for %BeamWeaver.Core.Message{role: :assistant} = message <- messages,
          do: BeamWeaver.MapAccess.get(message.response_metadata, :encrypted_reasoning)

    assistants = Enum.count(wire, &(&1["role"] == "assistant"))

    if assistants == length(tokens) and Enum.any?(tokens) do
      {wire, _rest} =
        Enum.map_reduce(wire, tokens, fn
          %{"role" => "assistant"} = message, [token | rest] ->
            {BeamWeaver.MapShape.put_optional(message, "reasoning", token), rest}

          message, rest ->
            {message, rest}
        end)

      %{body | "messages" => wire}
    else
      body
    end
  end

  defp replay_reasoning(body, _messages), do: body

  defp validate(body) do
    cond do
      body["temperature"] not in [nil, 1, 1.0] ->
        invalid(:temperature, "Savant uses temperature 1")

      body["reasoning_effort"] not in [nil, "low", "high", "max", "minimal", "medium", "xhigh"] ->
        invalid(:reasoning_effort, "Savant requires reasoning")

      body["tool_choice"] not in [nil, "auto", "none"] ->
        invalid(:tool_choice, "Savant accepts auto or none")

      true ->
        :ok
    end
  end

  defp invalid(param, message),
    do: {:error, Error.new(:unsupported_model_param, message, %{provider: :subq, params: [param]})}

  def count_tokens(model, input, opts), do: TokenCounter.count_text(model, input, opts)

  @impl true
  def forced_tool_choice?(_model, _opts), do: false

  @impl true
  def send_request(call, model, body, opts) do
    http = OpenAICompatibleClient.http(:subq, model, model.endpoint, opts, [])
    opts = Keyword.put(opts, :require_sse_done, true)

    case call do
      :invoke -> Client.post(http, body, opts, @decoder)
      :stream -> Client.stream_text(http, body, opts, @decoder)
      :stream_response -> Client.collect_chat_completion(http, body, opts, @decoder)
      :stream_events -> Client.stream_chat_completion(http, body, opts, @decoder, &decode_response(&1, opts))
    end
  end

  @impl true
  def decode_response(response, _opts) do
    with {:ok, message} <- ChatCompletions.Messages.response_to_message(response) do
      reasoning = get_in(response, ["choices", Access.at(0), "message", "reasoning"])

      # The reasoning is ciphertext: kept for the next turn, never shown.
      metadata =
        message.response_metadata
        |> Map.merge(%{model_provider: "subq", provider: :subq, api: :chat_completions})
        |> BeamWeaver.MapShape.put_optional(:encrypted_reasoning, reasoning)

      message = %{message | metadata: metadata, response_metadata: metadata}

      {:ok,
       put_image_tokens(message, get_in(response, ["usage", "prompt_tokens_details", "multimodal_tokens", "image"]))}
    end
  end

  # Image tokens bill at their own rate. SubQ reports them apart from the
  # OpenAI-style details, inside the prompt tokens.
  defp put_image_tokens(%{usage_metadata: %{} = usage} = message, count) when is_integer(count) do
    details = Map.put(usage[:input_token_details] || %{}, :image, count)
    %{message | usage_metadata: Map.put(usage, :input_token_details, details)}
  end

  defp put_image_tokens(message, _count), do: message

  @impl true
  def stream_metadata(model, body, opts) do
    model |> InvocationMetadata.provider(:subq, body, opts, :chat_completions) |> InvocationMetadata.to_metadata_map()
  end

  @impl true
  def parse_response(_model, message, opts), do: StructuredOutput.maybe_parse(message, opts, provider_name: "SubQ")
end
