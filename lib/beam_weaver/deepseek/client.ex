defmodule BeamWeaver.DeepSeek.Client do
  @moduledoc ~S"""
  Native DeepSeek HTTP client using `BeamWeaver.Transport`.

  Use this layer when your application owns provider request/response shapes.
  It accepts native bodies and returns decoded provider data or tagged errors;
  the model facade supplies portable message normalization and compatibility
  checks. Transport/replay overrides do not establish live provider access.

  Configure this client's credentials for its actual endpoint. Keep raw request
  headers/bodies out of logs. Stream consumers own consumption and cancellation;
  collected-response helpers wait for completion. The [DeepSeek guide](providers/deepseek.md)
  identifies the implemented endpoints and external-resource lifetimes.
  """

  use BeamWeaver.Provider.RedactedInspect

  alias BeamWeaver.Anthropic.Streaming, as: AnthropicStreaming
  alias BeamWeaver.Config
  alias BeamWeaver.Core.Error
  alias BeamWeaver.DeepSeek.Client.ResponseDecoder
  alias BeamWeaver.OpenAI.Streaming, as: OpenAIStreaming
  alias BeamWeaver.Provider.HTTPClient
  alias BeamWeaver.Provider.OpenAICompatibleClient, as: Compat
  alias BeamWeaver.Provider.OpenAICompatibleStreaming
  alias BeamWeaver.Provider.Options, as: ProviderOptions

  @default_base_url "https://api.deepseek.com"
  @default_timeout 15_000

  defstruct base_url: @default_base_url,
            beta_base_url: @default_base_url <> "/beta",
            anthropic_base_url: @default_base_url <> "/anthropic",
            endpoint: @default_base_url <> "/chat/completions",
            chat_completions_endpoint: @default_base_url <> "/chat/completions",
            beta_chat_completions_endpoint: @default_base_url <> "/beta/chat/completions",
            responses_endpoint: @default_base_url <> "/responses",
            completions_endpoint: @default_base_url <> "/beta/completions",
            models_endpoint: @default_base_url <> "/models",
            balance_endpoint: @default_base_url <> "/user/balance",
            search_endpoint: @default_base_url <> "/v1/tools/search",
            fetch_endpoint: @default_base_url <> "/v1/tools/fetch",
            files_endpoint: @default_base_url <> "/files",
            ocr_endpoint: @default_base_url <> "/v1/tools/ocr",
            speech_to_text_endpoint: @default_base_url <> "/v1/tools/asr",
            text_to_speech_endpoint: @default_base_url <> "/v1/tools/tts",
            anthropic_messages_endpoint: @default_base_url <> "/anthropic/v1/messages",
            api_key: nil,
            default_headers: [],
            transport: nil,
            transport_opts: [],
            timeout: @default_timeout

  @type t :: %__MODULE__{}

  @doc "Builds a DeepSeek client from keyword options."
  @spec new(keyword()) :: t()
  def new(opts \\ []) do
    base_url =
      opts
      |> Compat.configured_url(:base_url, [:deepseek, :base_url], @default_base_url)
      |> to_string()
      |> String.trim_trailing("/")

    api_root = api_root(base_url)
    base_url = if String.ends_with?(base_url, ["/beta", "/anthropic"]), do: api_root, else: base_url

    beta_base_url =
      Compat.configured_url(opts, :beta_base_url, [:deepseek, :beta_base_url], endpoint(api_root, "beta"))

    anthropic_base_url =
      Compat.configured_url(
        opts,
        :anthropic_base_url,
        [:deepseek, :anthropic_base_url],
        endpoint(api_root, "anthropic")
      )

    default_chat_endpoint = endpoint(base_url, "chat/completions")

    chat_completions_endpoint =
      Keyword.get(
        opts,
        :chat_completions_endpoint,
        Keyword.get(opts, :endpoint, default_chat_endpoint)
      )

    beta_chat_completions_endpoint =
      cond do
        Keyword.has_key?(opts, :beta_chat_completions_endpoint) -> Keyword.fetch!(opts, :beta_chat_completions_endpoint)
        chat_completions_endpoint != default_chat_endpoint -> chat_completions_endpoint
        true -> endpoint(beta_base_url, "chat/completions")
      end

    %__MODULE__{
      base_url: base_url,
      beta_base_url: beta_base_url,
      anthropic_base_url: anthropic_base_url,
      endpoint: Keyword.get(opts, :endpoint, chat_completions_endpoint),
      chat_completions_endpoint: chat_completions_endpoint,
      beta_chat_completions_endpoint: beta_chat_completions_endpoint,
      responses_endpoint: Keyword.get(opts, :responses_endpoint, endpoint(base_url, "responses")),
      completions_endpoint: Keyword.get(opts, :completions_endpoint, endpoint(beta_base_url, "completions")),
      models_endpoint: Keyword.get(opts, :models_endpoint, endpoint(base_url, "models")),
      balance_endpoint: Keyword.get(opts, :balance_endpoint, endpoint(base_url, "user/balance")),
      search_endpoint: Keyword.get(opts, :search_endpoint, endpoint(api_root, "v1/tools/search")),
      fetch_endpoint: Keyword.get(opts, :fetch_endpoint, endpoint(api_root, "v1/tools/fetch")),
      files_endpoint: Keyword.get(opts, :files_endpoint, endpoint(api_root, "files")),
      ocr_endpoint: Keyword.get(opts, :ocr_endpoint, endpoint(api_root, "v1/tools/ocr")),
      speech_to_text_endpoint: Keyword.get(opts, :speech_to_text_endpoint, endpoint(api_root, "v1/tools/asr")),
      text_to_speech_endpoint: Keyword.get(opts, :text_to_speech_endpoint, endpoint(api_root, "v1/tools/tts")),
      anthropic_messages_endpoint:
        Keyword.get(
          opts,
          :anthropic_messages_endpoint,
          endpoint(anthropic_base_url, "v1/messages")
        ),
      api_key: Config.option(opts, :api_key, [:deepseek, :api_key]),
      default_headers: Keyword.get(opts, :default_headers, []),
      transport: ProviderOptions.default_transport(Keyword.get(opts, :transport)),
      transport_opts: Keyword.get(opts, :transport_opts, []),
      timeout: Keyword.get(opts, :timeout, @default_timeout)
    }
  end

  @doc """
  Sends a native JSON request and returns the decoded provider payload or a tagged HTTP/transport error.
  """
  @spec chat_completions(t(), map(), keyword()) :: {:ok, map()} | {:error, Error.t()}
  def chat_completions(%__MODULE__{} = client, body, opts \\ []) when is_map(body) do
    client
    |> http(chat_endpoint(client, body, opts), opts)
    |> HTTPClient.post_json(body, opts)
    |> ResponseDecoder.json(opts)
  end

  @doc """
  Sends a streaming request and returns text deltas. Consume the returned enumerable to execute streaming work.
  """
  @spec chat_completions_stream(t(), map(), keyword()) :: {:ok, Enumerable.t()} | {:error, Error.t()}
  def chat_completions_stream(%__MODULE__{} = client, body, opts \\ []) when is_map(body) do
    client
    |> http(chat_endpoint(client, body, opts), opts)
    |> stream(body, opts, &OpenAICompatibleStreaming.text_deltas/1)
  end

  @doc """
  Collects the streaming provider response into its final decoded native payload, or returns an error.
  """
  @spec chat_completions_stream_response(t(), map(), keyword()) :: {:ok, map()} | {:error, Error.t()}
  def chat_completions_stream_response(%__MODULE__{} = client, body, opts \\ []) when is_map(body) do
    client
    |> http(chat_endpoint(client, body, opts), opts)
    |> HTTPClient.collect_sse(body, opts, &ResponseDecoder.chat_completions_stream_response(&1, opts))
  end

  @doc """
  Sends a streaming request and returns typed event envelopes. Consume once and handle terminal errors.
  """
  @spec chat_completions_stream_typed_events(t(), map(), keyword()) ::
          {:ok, Enumerable.t()} | {:error, Error.t()}
  def chat_completions_stream_typed_events(%__MODULE__{} = client, body, opts \\ []) when is_map(body) do
    client
    |> http(chat_endpoint(client, body, opts), opts)
    |> typed_stream(
      body,
      Keyword.put(opts, :parser_finalizer, &finish_chat_typed_events/1),
      &deepseek_chat_typed_events/2
    )
  end

  @doc """
  Sends a native JSON request and returns the decoded provider payload or a tagged HTTP/transport error.
  """
  @spec responses(t(), map(), keyword()) :: {:ok, map()} | {:error, Error.t()}
  def responses(%__MODULE__{} = client, body, opts \\ []) when is_map(body) do
    client
    |> http(client.responses_endpoint, opts)
    |> HTTPClient.post_json(body, opts)
    |> ResponseDecoder.json(opts)
  end

  @doc """
  Sends a streaming request and returns text deltas. Consume the returned enumerable to execute streaming work.
  """
  @spec responses_stream(t(), map(), keyword()) :: {:ok, Enumerable.t()} | {:error, Error.t()}
  def responses_stream(%__MODULE__{} = client, body, opts \\ []) when is_map(body),
    do: client |> http(client.responses_endpoint, opts) |> stream(body, opts, &OpenAIStreaming.text_deltas/1)

  @doc """
  Collects the streaming provider response into its final decoded native payload, or returns an error.
  """
  @spec responses_stream_response(t(), map(), keyword()) :: {:ok, map()} | {:error, Error.t()}
  def responses_stream_response(%__MODULE__{} = client, body, opts \\ []) when is_map(body) do
    client
    |> http(client.responses_endpoint, opts)
    |> HTTPClient.collect_sse(body, opts, &ResponseDecoder.responses_stream_response(&1, opts))
  end

  @doc """
  Returns the endpoint's streaming lifecycle events; use the typed model facade for a portable event contract.
  """
  @spec responses_stream_events(t(), map(), keyword()) :: {:ok, Enumerable.t()} | {:error, Error.t()}
  def responses_stream_events(%__MODULE__{} = client, body, opts \\ []) when is_map(body),
    do: client |> http(client.responses_endpoint, opts) |> stream(body, opts, &OpenAIStreaming.lifecycle_events/1)

  @doc """
  Sends a streaming request and returns typed event envelopes. Consume once and handle terminal errors.
  """
  @spec responses_stream_typed_events(t(), map(), keyword()) :: {:ok, Enumerable.t()} | {:error, Error.t()}
  def responses_stream_typed_events(%__MODULE__{} = client, body, opts \\ []) when is_map(body),
    do: client |> http(client.responses_endpoint, opts) |> typed_stream(body, opts, &deepseek_responses_typed_events/1)

  @doc """
  Sends a native JSON request and returns the decoded provider payload or a tagged HTTP/transport error.
  """
  @spec completions(t(), map(), keyword()) :: {:ok, map()} | {:error, Error.t()}
  def completions(%__MODULE__{} = client, body, opts \\ []) when is_map(body) do
    client
    |> http(client.completions_endpoint, opts)
    |> HTTPClient.post_json(body, opts)
    |> ResponseDecoder.json(opts)
  end

  @doc """
  Sends a streaming request and returns text deltas. Consume the returned enumerable to execute streaming work.
  """
  @spec completions_stream(t(), map(), keyword()) :: {:ok, Enumerable.t()} | {:error, Error.t()}
  def completions_stream(%__MODULE__{} = client, body, opts \\ []) when is_map(body),
    do: client |> http(client.completions_endpoint, opts) |> stream(body, opts, &OpenAIStreaming.text_deltas/1)

  @doc """
  Collects the streaming provider response into its final decoded native payload, or returns an error.
  """
  @spec completions_stream_response(t(), map(), keyword()) :: {:ok, map()} | {:error, Error.t()}
  def completions_stream_response(%__MODULE__{} = client, body, opts \\ []) when is_map(body) do
    client
    |> http(client.completions_endpoint, opts)
    |> HTTPClient.collect_sse(body, opts, &ResponseDecoder.completions_stream_response(&1, opts))
  end

  @doc """
  Lists provider model data; this does not execute inference or alter local profiles.
  """
  @spec models(t(), keyword()) :: {:ok, map()} | {:error, Error.t()}
  def models(%__MODULE__{} = client, opts \\ []),
    do: client |> http(client.models_endpoint, opts) |> HTTPClient.get(opts) |> ResponseDecoder.json(opts)

  @doc """
  Reads native account balance data with the configured credentials.
  """
  @spec balance(t(), keyword()) :: {:ok, map()} | {:error, Error.t()}
  def balance(%__MODULE__{} = client, opts \\ []),
    do: client |> http(client.balance_endpoint, opts) |> HTTPClient.get(opts) |> ResponseDecoder.json(opts)

  @doc """
  Searches the web using the standalone Search API. Accepts the native body
  (`query`, optional `count`, `ori_question`, `localization`, `need_content`).
  Only HTTP 200 responses with non-empty `results` are billable, at $0.75/1,000
  successful requests. Empty results are returned unchanged.
  """
  @spec search(t(), map(), keyword()) :: {:ok, map()} | {:error, Error.t()}
  def search(%__MODULE__{} = client, body, opts \\ []) when is_map(body) do
    client
    |> http(client.search_endpoint, opts)
    |> HTTPClient.post_json(body, opts)
    |> ResponseDecoder.json(opts)
  end

  @doc """
  Fetches a web page as Markdown using the standalone Fetch API (`%{url: url}`).
  Only successful requests returning content are billable, at $0.75/1,000
  requests. Returns the provider's `title` and `content` without rewriting them.
  """
  @spec fetch(t(), map(), keyword()) :: {:ok, map()} | {:error, Error.t()}
  def fetch(%__MODULE__{} = client, body, opts \\ []) when is_map(body) do
    client
    |> http(client.fetch_endpoint, opts)
    |> HTTPClient.post_json(body, opts)
    |> ResponseDecoder.json(opts)
  end

  @file_purposes ~w(user_data text_recognition rich_layout_recognition)
  @file_opts [:filename, :purpose, :content_type, :expires_after]

  @doc """
  Uploads a file to DeepSeek's Files API and returns its file object, whose
  `"id"` a message can reference.

  `data` is the file's bytes. `filename:` is required. `purpose:` is
  `:user_data` (the default) for an image, plain text, a spreadsheet or an
  ebook, and `:text_recognition` or `:rich_layout_recognition` for a document
  DeepSeek parses during the upload (PDF, Word, PowerPoint or a scanned
  image), which is billed per page. `expires_after:` is a lifetime in seconds,
  from 3,600 to 2,592,000; without it the file is kept.

  Parsing happens before the reply, so give a document a longer `timeout:`
  than the client's (DeepSeek allows an upload 120 seconds).
  """
  @spec upload_file(t(), binary(), keyword()) :: {:ok, map()} | {:error, Error.t()}
  def upload_file(%__MODULE__{} = client, data, opts) when is_binary(data) and is_list(opts) do
    {file_opts, opts} = Keyword.split(opts, @file_opts)
    purpose = file_opts |> Keyword.get(:purpose, "user_data") |> to_string()

    with :ok <- validate_file(file_opts, purpose, @file_purposes),
         {:ok, expiry} <- file_expiry(file_opts[:expires_after]) do
      # DeepSeek reads `purpose` before the file.
      fields = [{"purpose", purpose}] ++ expiry ++ [{"file", file_part(data, file_opts)}]

      client
      |> http(client.files_endpoint, opts)
      |> HTTPClient.post_multipart(fields, opts)
      |> ResponseDecoder.json(opts)
    end
  end

  @doc """
  Lists uploaded files. `params` takes `after` (a file ID cursor), `limit`
  (1 to 1,000), `order` (`asc` or `desc`) and `purpose`.
  """
  @spec list_files(t(), map() | keyword(), keyword()) :: {:ok, map()} | {:error, Error.t()}
  def list_files(%__MODULE__{} = client, params \\ %{}, opts \\ []) do
    query =
      params
      |> Map.new(fn {key, value} -> {to_string(key), to_string(value)} end)
      |> URI.encode_query()

    endpoint = if query == "", do: client.files_endpoint, else: client.files_endpoint <> "?" <> query
    client |> http(endpoint, opts) |> HTTPClient.get(opts) |> ResponseDecoder.json(opts)
  end

  @doc "Returns the file object of an uploaded file."
  @spec retrieve_file(t(), String.t(), keyword()) :: {:ok, map()} | {:error, Error.t()}
  def retrieve_file(%__MODULE__{} = client, file_id, opts \\ []) when is_binary(file_id),
    do: client |> http(file_endpoint(client, file_id), opts) |> HTTPClient.get(opts) |> ResponseDecoder.json(opts)

  @doc "Deletes an uploaded file. Your application owns the lifetime of what it uploads."
  @spec delete_file(t(), String.t(), keyword()) :: {:ok, map()} | {:error, Error.t()}
  def delete_file(%__MODULE__{} = client, file_id, opts \\ []) when is_binary(file_id),
    do: client |> http(file_endpoint(client, file_id), opts) |> HTTPClient.delete(opts) |> ResponseDecoder.json(opts)

  @doc """
  Recognizes the text of a PDF, Word or PowerPoint document or an image and
  returns it page by page, without storing the file.

  `data` is the file's bytes and `filename:` is required. `purpose:` is
  `:text_recognition` (the default), which reads the text of Word and
  PowerPoint files directly, or `:rich_layout_recognition`, which recognizes
  every page. A successful recognition costs $0.225 per 1,000 pages.
  """
  @spec ocr(t(), binary(), keyword()) :: {:ok, map()} | {:error, Error.t()}
  def ocr(%__MODULE__{} = client, data, opts) when is_binary(data) and is_list(opts) do
    {file_opts, opts} = Keyword.split(opts, @file_opts)
    purpose = file_opts |> Keyword.get(:purpose, "text_recognition") |> to_string()

    with :ok <- validate_file(file_opts, purpose, @file_purposes -- ["user_data"]) do
      client
      |> http(client.ocr_endpoint, opts)
      |> HTTPClient.post_multipart([{"file", file_part(data, file_opts)}, {"purpose", purpose}], opts)
      |> ResponseDecoder.json(opts)
    end
  end

  @doc """
  Transcribes an audio file and returns `"text"`, `"duration_ms"` and
  `"request_id"`.

  `data` is 16-bit PCM WAV or Ogg Opus audio of at most 8 MiB and 120
  seconds, and `filename:` is required.
  """
  @spec speech_to_text(t(), binary(), keyword()) :: {:ok, map()} | {:error, Error.t()}
  def speech_to_text(%__MODULE__{} = client, data, opts) when is_binary(data) and is_list(opts) do
    {file_opts, opts} = Keyword.split(opts, @file_opts)

    with :ok <- validate_file(file_opts, nil, [nil]) do
      client
      |> http(client.speech_to_text_endpoint, opts)
      |> HTTPClient.post_multipart([{"file", file_part(data, file_opts)}], opts)
      |> ResponseDecoder.json(opts)
    end
  end

  @doc """
  Reads text aloud and returns `%{audio: bytes, content_type: type}`.

  The native body takes `text` (required), `voice_id` (`"stella"` or
  `"tide"`), `format` (`"wav"`, the default, or `"pcm"` for raw 16-bit mono
  PCM at 24 kHz) and `filter_markdown`.
  """
  @spec text_to_speech(t(), map(), keyword()) :: {:ok, map()} | {:error, Error.t()}
  def text_to_speech(%__MODULE__{} = client, body, opts \\ []) when is_map(body) do
    client
    |> http(client.text_to_speech_endpoint, opts)
    |> HTTPClient.post_json(body, opts)
    |> ResponseDecoder.binary(opts)
  end

  defp file_endpoint(client, file_id), do: client.files_endpoint <> "/" <> URI.encode(file_id, &URI.char_unreserved?/1)

  defp file_part(data, file_opts),
    do: {:file, data, Keyword.take(file_opts, [:filename, :content_type])}

  defp validate_file(file_opts, purpose, purposes) do
    cond do
      not is_binary(file_opts[:filename]) or file_opts[:filename] == "" ->
        file_error("DeepSeek file requests need filename:", :filename, file_opts[:filename])

      purpose not in purposes ->
        file_error("DeepSeek file purpose is not supported here", :purpose, purpose, supported: purposes)

      true ->
        :ok
    end
  end

  defp file_expiry(nil), do: {:ok, []}

  defp file_expiry(seconds) when is_integer(seconds) and seconds in 3_600..2_592_000,
    do: {:ok, [{"expires_after[anchor]", "created_at"}, {"expires_after[seconds]", seconds}]}

  defp file_expiry(value),
    do: file_error("DeepSeek expires_after is a number of seconds from 3600 to 2592000", :expires_after, value)

  defp file_error(message, param, value, details \\ []) do
    {:error,
     Error.new(
       :invalid_request,
       message,
       Enum.into(details, %{provider: :deepseek, param: param, value: inspect(value)})
     )}
  end

  @doc """
  Sends a native JSON request and returns the decoded provider payload or a tagged HTTP/transport error.
  """
  @spec anthropic_messages(t(), map(), keyword()) :: {:ok, map()} | {:error, Error.t()}
  def anthropic_messages(%__MODULE__{} = client, body, opts \\ []) when is_map(body) do
    client
    |> anthropic_http(opts)
    |> HTTPClient.post_json(body, opts)
    |> ResponseDecoder.json(opts)
  end

  @doc """
  Sends a streaming request and returns text deltas. Consume the returned enumerable to execute streaming work.
  """
  @spec anthropic_messages_stream(t(), map(), keyword()) :: {:ok, Enumerable.t()} | {:error, Error.t()}
  def anthropic_messages_stream(%__MODULE__{} = client, body, opts \\ []) when is_map(body),
    do: client |> anthropic_http(opts) |> stream(body, opts, &AnthropicStreaming.text_deltas/1)

  @doc """
  Collects the streaming provider response into its final decoded native payload, or returns an error.
  """
  @spec anthropic_messages_stream_response(t(), map(), keyword()) :: {:ok, map()} | {:error, Error.t()}
  def anthropic_messages_stream_response(%__MODULE__{} = client, body, opts \\ []) when is_map(body) do
    client
    |> anthropic_http(opts)
    |> HTTPClient.collect_sse(body, opts, &ResponseDecoder.anthropic_stream_response(&1, opts))
  end

  @doc """
  Returns the endpoint's streaming lifecycle events; use the typed model facade for a portable event contract.
  """
  @spec anthropic_messages_stream_events(t(), map(), keyword()) :: {:ok, Enumerable.t()} | {:error, Error.t()}
  def anthropic_messages_stream_events(%__MODULE__{} = client, body, opts \\ []) when is_map(body),
    do: client |> anthropic_http(opts) |> stream(body, opts, &AnthropicStreaming.lifecycle_events/1)

  @doc """
  Sends a streaming request and returns typed event envelopes. Consume once and handle terminal errors.
  """
  @spec anthropic_messages_stream_typed_events(t(), map(), keyword()) ::
          {:ok, Enumerable.t()} | {:error, Error.t()}
  def anthropic_messages_stream_typed_events(%__MODULE__{} = client, body, opts \\ []) when is_map(body),
    do: client |> anthropic_http(opts) |> typed_stream(body, opts, &deepseek_anthropic_typed_events/2)

  @doc "Returns a normalized endpoint for a base URL and path."
  @spec endpoint(String.t(), String.t()) :: String.t()
  def endpoint(base_url, path), do: Compat.endpoint(base_url, path)

  defp stream(http, body, opts, parser),
    do: HTTPClient.stream_sse(http, body, opts, parser, &ResponseDecoder.stream_error(&1, opts))

  defp typed_stream(http, body, opts, parser),
    do: HTTPClient.stream_typed_sse(http, body, opts, parser, &ResponseDecoder.stream_error(&1, opts))

  defp http(client, endpoint, opts),
    do: Compat.http(:deepseek, client, endpoint, opts, [Compat.user_agent(opts, "beam_weaver-deepseek/0.1")])

  defp anthropic_http(client, opts) do
    headers = [
      {"anthropic-version", Keyword.get(opts, :anthropic_version, "2023-06-01")},
      Compat.user_agent(opts, "beam_weaver-deepseek/0.1")
    ]

    http = Compat.http(:deepseek, client, client.anthropic_messages_endpoint, opts, headers)
    %{http | auth_header: "x-api-key", auth_prefix: nil}
  end

  defp chat_endpoint(client, body, opts) do
    if Keyword.get(opts, :beta, false) or prefix_request?(body) or strict_tools?(body),
      do: client.beta_chat_completions_endpoint,
      else: client.chat_completions_endpoint
  end

  defp prefix_request?(body) do
    body
    |> field("messages", [])
    |> List.wrap()
    |> Enum.any?(fn message ->
      field(message, "role") == "assistant" and field(message, "prefix") == true
    end)
  end

  defp strict_tools?(body) do
    body
    |> field("tools", [])
    |> List.wrap()
    |> Enum.any?(fn tool ->
      field(tool, "strict") == true or field(field(tool, "function", %{}), "strict") == true
    end)
  end

  defp field(map, name, default \\ nil)

  defp field(map, name, default) when is_map(map) do
    Map.get(map, name, Map.get(map, String.to_atom(name), default))
  end

  defp field(_value, _name, default), do: default

  defp api_root(base_url) do
    base_url = String.trim_trailing(base_url, "/")

    case Enum.find(["/v1", "/beta", "/anthropic"], &String.ends_with?(base_url, &1)) do
      nil -> base_url
      suffix -> base_url |> String.replace_suffix(suffix, "") |> api_root()
    end
  end

  # Parses a batch of a live Chat Completions stream, holding its `Done`
  # events back for the complete reply that ends the stream.
  defp deepseek_chat_typed_events(events, state) do
    typed =
      OpenAICompatibleStreaming.typed_events(events, %{
        provider: :deepseek,
        choice_usage: false,
        include_chunk_id: true,
        reasoning_index: 0,
        unknown_delta_key: :deepseek_delta
      })

    OpenAICompatibleStreaming.hold_events(server_tool_events(events) ++ typed, events, state)
  end

  # While DeepSeek runs its web tools it reports each step next to the choice's
  # delta: `step_reasoning_done`, `call_started` and `call_completed`. They
  # are passed on as custom events named `:server_tool_event`.
  defp server_tool_events(events) do
    for %{"data" => %{"choices" => choices}} <- events,
        is_list(choices),
        %{"server_tool_event" => %{} = event} <- choices do
      BeamWeaver.Stream.envelope(
        %BeamWeaver.Stream.Events.Custom{payload: %{name: :server_tool_event, payload: event}},
        metadata: %{provider: :deepseek}
      )
    end
  end

  # Ends a live Chat Completions stream with the complete reply: the response
  # the stream's events add up to, decoded like a non-streamed one. A stream
  # without choices has no reply.
  defp finish_chat_typed_events(state) do
    OpenAICompatibleStreaming.finish_typed_events(state, :deepseek, fn events ->
      case events |> ResponseDecoder.reduce_chat_events(nil) |> ResponseDecoder.chat_stream_response() do
        {:ok, response} -> BeamWeaver.DeepSeek.Messages.chat_response_to_message(response)
        {:error, _error} -> :none
      end
    end)
  end

  defp deepseek_responses_typed_events(events) do
    events
    |> BeamWeaver.OpenAI.Streaming.typed_events()
    |> Enum.map(fn
      %BeamWeaver.Stream.Envelope{event: %BeamWeaver.Stream.Events.Message{message: message}} = envelope ->
        response = message.response_metadata.raw_provider_response

        case BeamWeaver.DeepSeek.Messages.responses_to_message(response) do
          {:ok, message} -> %{envelope | event: %BeamWeaver.Stream.Events.Message{message: message}}
          {:error, error} -> %{envelope | event: %BeamWeaver.Stream.Events.Error{error: error}}
        end

      envelope ->
        envelope
    end)
    |> Enum.map(&put_deepseek_provider/1)
  end

  defp deepseek_anthropic_typed_events(events, state) do
    {events, state} = BeamWeaver.Anthropic.Streaming.typed_events(events, state)
    {Enum.map(events, &put_deepseek_provider/1), state}
  end

  defp put_deepseek_provider(%BeamWeaver.Stream.Envelope{} = envelope) do
    %{envelope | metadata: Map.put(envelope.metadata || %{}, :provider, :deepseek)}
  end
end
