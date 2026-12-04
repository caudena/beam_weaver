defmodule BeamWeaver.Agent.Middleware.ModelFallback do
  @moduledoc """
  Falls back to alternate models when the primary model call fails.

  Options:

    * `:fallbacks` - the models to try, in order: model values or
      `"provider:model"` strings, which are resolved the way an agent's
      `model` declaration is.
    * `:retry_on` - which errors switch models: `:error` (the default, every
      error), an error type or a list of types, or a function of the error.
    * `:eligible?` - optional one-argument function checked just before each
      fallback attempt. Returning false skips that model and preserves the
      latest error when no eligible fallback remains.
    * `:primary_eligible?` - optional one-argument function checked before the
      primary attempt. Returning false skips it and tries eligible fallbacks;
      an unavailable error is returned if none can answer.

  A fallback gets the agent's model options that its profile takes, such as
  `temperature:`; the ones it doesn't take, such as `top_k:` for an OpenAI
  model, are left out. The settings of the agent's model itself
  (`api_key:`, `base_url:`, `endpoint:`, `transport:`, `extra_body:` and the
  like) never reach a fallback, which uses its own: when a fallback's API key
  isn't in your configuration, pass a model value with `api_key:`.
  """

  use BeamWeaver.Agent.Middleware

  alias BeamWeaver.Agent.Middleware.Helpers
  alias BeamWeaver.Agent.ModelRequest
  alias BeamWeaver.Agent.ModelResolver
  alias BeamWeaver.Agent.ProviderProfile
  alias BeamWeaver.Core.Error

  defstruct fallbacks: [], retry_on: :error, eligible?: nil, primary_eligible?: nil

  def new(opts \\ []) do
    eligible? = Keyword.get(opts, :eligible?)
    primary_eligible? = Keyword.get(opts, :primary_eligible?)

    unless is_nil(eligible?) or is_function(eligible?, 1),
      do: raise(ArgumentError, "eligible? must be a one-argument function")

    unless is_nil(primary_eligible?) or is_function(primary_eligible?, 1),
      do: raise(ArgumentError, "primary_eligible? must be a one-argument function")

    %__MODULE__{
      fallbacks: opts |> Keyword.get(:fallbacks, Keyword.get(opts, :models, [])) |> Enum.map(&resolve_model!/1),
      retry_on: Keyword.get(opts, :retry_on, :error),
      eligible?: eligible?,
      primary_eligible?: primary_eligible?
    }
  end

  @impl true
  def name(_middleware), do: :model_fallback

  @impl true
  def wrap_model_call(%__MODULE__{} = middleware, %ModelRequest{} = request, handler) do
    if eligible?(middleware.primary_eligible?, request.model) do
      case handler.(request) do
        {:error, %Error{} = error} = result ->
          if fallback_error?(middleware.retry_on, error) do
            try_fallbacks(middleware.fallbacks, request, handler, result, middleware.eligible?)
          else
            result
          end

        other ->
          other
      end
    else
      unavailable =
        {:error, Error.new(:model_unavailable, "primary model is temporarily unavailable", %{retryable: true})}

      try_fallbacks(middleware.fallbacks, request, handler, unavailable, middleware.eligible?)
    end
  end

  defp resolve_model!(spec) when is_binary(spec) or is_atom(spec) do
    case ModelResolver.resolve_model(spec, ProviderProfile.apply_provider_profile(to_string(spec))) do
      {:ok, model} -> model
      {:error, %Error{} = error} -> raise ArgumentError, "invalid fallback model #{inspect(spec)}: #{error.message}"
    end
  end

  defp resolve_model!(model), do: model

  defp try_fallbacks([], _request, _handler, result, _eligible?), do: result

  defp try_fallbacks([model | rest], request, handler, last_error, eligible?) do
    if eligible?(eligible?, model) do
      request
      |> ModelRequest.override(
        model: model,
        model_opts: Helpers.call_options_for(request.model_opts || [], request.model, model)
      )
      |> handler.()
      |> case do
        {:error, %Error{}} = error -> try_fallbacks(rest, request, handler, error, eligible?)
        other -> other
      end
    else
      try_fallbacks(rest, request, handler, last_error, eligible?)
    end
  end

  defp eligible?(nil, _model), do: true
  defp eligible?(fun, model) when is_function(fun, 1), do: fun.(model) == true

  defp fallback_error?(:error, %Error{}), do: true
  defp fallback_error?(:all, _error), do: true
  defp fallback_error?(type, %Error{type: type}) when is_atom(type), do: true
  defp fallback_error?(types, %Error{type: type}) when is_list(types), do: type in types
  defp fallback_error?(fun, error) when is_function(fun, 1), do: fun.(error) == true
  defp fallback_error?(_retry_on, _error), do: false
end
