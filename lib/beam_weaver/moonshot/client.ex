defmodule BeamWeaver.Moonshot.Client do
  @moduledoc ~S"""
  Native Moonshot HTTP client using `BeamWeaver.Transport`.

  Use this layer when your application owns provider request/response shapes.
  It accepts native bodies and returns decoded provider data or tagged errors;
  the model facade supplies portable message normalization and compatibility
  checks. Transport/replay overrides do not establish live provider access.

  Configure this client's credentials for its actual endpoint. Keep raw request
  headers/bodies out of logs. Stream consumers own consumption and cancellation;
  collected-response helpers wait for completion. The [Moonshot guide](providers/moonshot.md)
  identifies the implemented endpoints and external-resource lifetimes.
  """

  use BeamWeaver.Provider.RedactedInspect

  alias BeamWeaver.Config
  alias BeamWeaver.Core.Error
  alias BeamWeaver.Moonshot.{Messages, Streaming}
  alias BeamWeaver.OpenAI.Client, as: OpenAIClient
  alias BeamWeaver.Provider.HTTPClient
  alias BeamWeaver.Provider.OpenAICompatibleClient, as: Compat
  alias BeamWeaver.Provider.OpenAICompatibleStreaming
  alias BeamWeaver.Provider.Options, as: ProviderOptions
  alias BeamWeaver.Provider.ResponseDecoder
  alias BeamWeaver.Transport.Request

  @default_base_url "https://api.moonshot.ai/v1"
  @default_timeout 15_000

  @header_fields [
    msh_context_cache_token_saved: "msh-context-cache-token-saved",
    msh_usage_cache_write_tokens_5m: "msh-usage-cache-write-tokens-5m",
    msh_usage_cache_write_tokens_1h: "msh-usage-cache-write-tokens-1h",
    msh_gid: "msh-gid",
    msh_org_id: "msh-org-id",
    msh_project_id: "msh-project-id",
    msh_request_id: "msh-request-id",
    msh_request_signature: "msh-request-signature",
    msh_request_timestamp: "msh-request-timestamp",
    msh_trace_mode: "msh-trace-mode",
    msh_uid: "msh-uid",
    x_msh_trace_id: "x-msh-trace-id"
  ]

  defstruct base_url: @default_base_url,
            endpoint: @default_base_url <> "/chat/completions",
            chat_completions_endpoint: @default_base_url <> "/chat/completions",
            responses_endpoint: @default_base_url <> "/responses",
            count_tokens_endpoint: @default_base_url <> "/tokenizers/estimate-token-count",
            signatures_endpoint: @default_base_url <> "/signatures/verify",
            api_key: nil,
            default_headers: [],
            transport: nil,
            transport_opts: [],
            timeout: @default_timeout

  @type t :: %__MODULE__{}

  @doc """
  Builds client connection settings from explicit options and provider application configuration; makes no request.
  """
  @spec new(keyword()) :: t()
  def new(opts \\ []) do
    base_url = Compat.configured_url(opts, :base_url, [:moonshot, :base_url], @default_base_url)
    chat_endpoint = endpoint(base_url, "chat/completions")

    %__MODULE__{
      base_url: base_url,
      endpoint: Keyword.get(opts, :endpoint, chat_endpoint),
      chat_completions_endpoint: Keyword.get(opts, :chat_completions_endpoint, chat_endpoint),
      responses_endpoint: Keyword.get(opts, :responses_endpoint, endpoint(base_url, "responses")),
      count_tokens_endpoint:
        Keyword.get(opts, :count_tokens_endpoint, endpoint(base_url, "tokenizers/estimate-token-count")),
      signatures_endpoint: Keyword.get(opts, :signatures_endpoint, endpoint(base_url, "signatures/verify")),
      api_key: Config.option(opts, :api_key, [:moonshot, :api_key]),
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
  def chat_completions(%__MODULE__{} = client, body, opts \\ []) when is_map(body),
    do: client |> http(client.chat_completions_endpoint, opts) |> OpenAIClient.post(body, opts, decoder())

  @doc """
  Sends a streaming request and returns text deltas. Consume the returned enumerable to execute streaming work.
  """
  @spec chat_completions_stream(t(), map(), keyword()) :: {:ok, Enumerable.t()} | {:error, Error.t()}
  def chat_completions_stream(%__MODULE__{} = client, body, opts \\ []) when is_map(body) do
    client
    |> http(client.chat_completions_endpoint, opts)
    |> OpenAIClient.stream_text(body, opts, decoder(), &OpenAICompatibleStreaming.text_deltas/1)
  end

  @doc """
  Collects the streaming provider response into its final decoded native payload, or returns an error.
  """
  @spec chat_completions_stream_response(t(), map(), keyword()) ::
          {:ok, BeamWeaver.Core.Message.t()} | {:error, Error.t()}
  def chat_completions_stream_response(%__MODULE__{} = client, body, opts \\ []) when is_map(body) do
    client
    |> http(client.chat_completions_endpoint, opts)
    |> OpenAIClient.collect_chat_message(body, opts, decoder())
  end

  @doc """
  Sends a streaming request and returns typed event envelopes. Consume once and handle terminal errors.
  """
  @spec chat_completions_stream_typed_events(t(), map(), keyword()) ::
          {:ok, Enumerable.t()} | {:error, Error.t()}
  def chat_completions_stream_typed_events(%__MODULE__{} = client, body, opts \\ []) when is_map(body) do
    client
    |> http(client.chat_completions_endpoint, opts)
    |> OpenAIClient.stream_chat_message(body, opts, decoder())
  end

  @doc "Sends a native Kimi Responses request."
  def responses(%__MODULE__{} = client, body, opts \\ []) when is_map(body),
    do: client |> http(client.responses_endpoint, opts) |> OpenAIClient.post(body, opts, decoder())

  @doc "Streams text deltas from Kimi Responses."
  def responses_stream(%__MODULE__{} = client, body, opts \\ []) when is_map(body),
    do: client |> http(client.responses_endpoint, opts) |> OpenAIClient.stream_text(body, opts, decoder())

  @doc "Collects a streamed Kimi response."
  def responses_stream_response(%__MODULE__{} = client, body, opts \\ []) when is_map(body),
    do: client |> http(client.responses_endpoint, opts) |> OpenAIClient.collect_response(body, opts, decoder())

  @doc "Streams typed Kimi Responses events."
  def responses_stream_typed_events(%__MODULE__{} = client, body, opts \\ []) when is_map(body),
    do:
      client
      |> http(client.responses_endpoint, opts)
      |> OpenAIClient.stream_responses(body, opts, decoder(), &Messages.responses_to_message/1)

  @doc """
  Calls the provider counting/estimation endpoint with a native body; returns decoded provider data or an error.
  """
  @spec estimate_token_count(t(), map(), keyword()) :: {:ok, map()} | {:error, Error.t()}
  def estimate_token_count(%__MODULE__{} = client, body, opts \\ []) when is_map(body),
    do: client |> http(client.count_tokens_endpoint, opts) |> OpenAIClient.post(body, opts, decoder())

  @nonce_header "x-msh-request-nonce"

  @doc """
  Returns a random nonce for a signed request, a UUID as Kimi recommends.

  Pass it to a call as `request_nonce:`. The reply's
  `response_metadata.request_signature` then holds what `verify_signature/3`
  takes.
  """
  @spec request_nonce() :: String.t()
  def request_nonce do
    <<a::32, b::16, _version::4, c::12, _variant::2, d::14, e::48>> = :crypto.strong_rand_bytes(16)

    [<<a::32>>, <<b::16>>, <<4::4, c::12>>, <<2::2, d::14>>, <<e::48>>]
    |> Enum.map_join("-", &Base.encode16(&1, case: :lower))
  end

  @doc """
  Asks Kimi whether a request signature is genuine.

  `signature` is a reply's `response_metadata.request_signature`: the `nonce`
  the request sent, the `timestamp` and `signature` Kimi answered with, and
  the `model`. Returns `{:ok, %{"valid" => true}}` for a request the Kimi API
  accepted for that model. Kimi keeps no record of nonces, so the same values
  verify again: guard against replay and stale timestamps yourself.
  """
  @spec verify_signature(t(), map(), keyword()) :: {:ok, map()} | {:error, Error.t()}
  def verify_signature(%__MODULE__{} = client, signature, opts \\ []) when is_map(signature) do
    body =
      for key <- [:nonce, :timestamp, :model, :signature],
          value = Map.get(signature, key) || Map.get(signature, Atom.to_string(key)),
          into: %{},
          do: {Atom.to_string(key), value}

    client |> http(client.signatures_endpoint, opts) |> OpenAIClient.post(body, opts, decoder())
  end

  @doc false
  # Sends the call's `request_nonce:` as Kimi's nonce header.
  @spec put_request_nonce(keyword()) :: keyword()
  def put_request_nonce(opts) do
    case Keyword.get(opts, :request_nonce) do
      nonce when is_binary(nonce) and nonce != "" ->
        Keyword.update(opts, :headers, [{@nonce_header, nonce}], &(List.wrap(&1) ++ [{@nonce_header, nonce}]))

      _none ->
        opts
    end
  end

  @doc false
  # The signature of a reply to a request that sent a nonce, ready for
  # `verify_signature/3`.
  @spec put_request_signature(BeamWeaver.Core.Message.t(), keyword()) :: BeamWeaver.Core.Message.t()
  def put_request_signature(%BeamWeaver.Core.Message{response_metadata: metadata} = message, opts) do
    headers = Map.get(metadata, :headers) || %{}

    with nonce when is_binary(nonce) and nonce != "" <- Keyword.get(opts, :request_nonce),
         signature when is_binary(signature) <- headers[:msh_request_signature],
         {timestamp, ""} <- Integer.parse(to_string(headers[:msh_request_timestamp])) do
      request_signature = %{nonce: nonce, timestamp: timestamp, signature: signature, model: metadata[:model]}
      %{message | response_metadata: Map.put(metadata, :request_signature, request_signature)}
    else
      _unsigned -> message
    end
  end

  def put_request_signature(message, _opts), do: message

  @doc """
  Builds the normalized transport request for inspection or explicit dispatch; does not send it.
  """
  @spec request(t(), map(), keyword()) :: Request.t()
  def request(%__MODULE__{} = client, body, opts \\ []) when is_map(body),
    do: client |> http(client.endpoint, opts) |> HTTPClient.request(body, opts)

  @doc "Returns a Moonshot API endpoint for a base URL and path."
  @spec endpoint(String.t(), String.t()) :: String.t()
  def endpoint(base_url, path), do: Compat.endpoint(base_url, path)

  defp http(client, endpoint, opts),
    do: Compat.http(:moonshot, client, endpoint, opts, [Compat.user_agent(opts, "beam_weaver-moonshot/0.1")])

  defp decoder do
    %{
      provider: :moonshot,
      header_fields: @header_fields,
      header_summary: [request_id: :msh_request_id],
      context_overflow?: &context_overflow?/3,
      error_type: &error_type/3,
      stream: Streaming.config()
    }
  end

  # Kimi names the error in `type`, such as `exceeded_current_quota_error`
  # (HTTP 429 or 403, an exhausted balance or suspended account), which
  # retrying can't fix, or `content_filter` (HTTP 400). Its other errors
  # follow their HTTP status, such as `engine_overloaded_error`, a 429.
  defp error_type(_status, provider_error, _message) do
    names = [ResponseDecoder.error_field(provider_error, "code"), ResponseDecoder.error_field(provider_error, "type")]

    cond do
      "exceeded_current_quota_error" in names -> :billing_exhausted
      "content_filter" in names -> :content_filter
      true -> nil
    end
  end

  defp context_overflow?(400, provider_error, message) when is_binary(message) do
    code = ResponseDecoder.error_field(provider_error, "code")
    normalized = String.downcase(message)

    code in ["context_length_exceeded", "prompt_too_long"] or
      String.contains?(normalized, [
        "input token length too long",
        "exceeded model token limit",
        "exceeds the model specification",
        "context length",
        "too many tokens"
      ])
  end

  defp context_overflow?(_status, _provider_error, _message), do: false
end
