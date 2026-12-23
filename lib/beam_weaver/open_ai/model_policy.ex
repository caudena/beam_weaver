defmodule BeamWeaver.OpenAI.ModelPolicy do
  @moduledoc false

  alias BeamWeaver.Core.Error
  alias BeamWeaver.Models.Profile
  alias BeamWeaver.Models.ProfileRegistry

  # A Healthcare or Law configuration follows the rules of the model it is built on.
  @gpt63_models ~w(gpt-6.3-astra gpt-6.3-astra-healthcare)
  # GPT-6.2 and later: instructions follow the input, and Flex is not offered.
  @gpt62_models @gpt63_models ++
                  ~w(gpt-6.2-astra gpt-6.2-sol gpt-6.2-astra-law gpt-6.2-astra-healthcare gpt-6.2-sol-healthcare)
  @gpt6_reasoning_required @gpt62_models ++
                             ~w(gpt-6-astra gpt-6.1-sol gpt-6-astra-healthcare gpt-6.1-sol-healthcare gpt-6-astra-law)
  @gpt6_optional_reasoning ~w(gpt-6.1-terra gpt-6-sol gpt-6-luna gpt-6.1-terra-healthcare gpt-6-luna-healthcare)
  @gpt6_models @gpt6_reasoning_required ++ @gpt6_optional_reasoning ++ ~w(gpt-6-cyber gpt-6-rosalind)

  @doc """
  Returns the constructor default temperature for a model when the caller did
  not set one explicitly.
  """
  @spec default_temperature(String.t() | nil, term()) :: term()
  def default_temperature(model, nil) do
    if o1_model?(model), do: 1, else: nil
  end

  def default_temperature(_model, temperature), do: temperature

  @doc """
  Returns the temperature that may be sent for a request.

  GPT-5 and GPT-6 family models reject temperature except when reasoning
  effort is explicitly `none`. GPT-6 Astra and GPT-6.1 Sol reject `none` reasoning.
  """
  @spec request_temperature(String.t() | nil, term(), map() | nil) :: term()
  def request_temperature(model, temperature, reasoning) do
    cond do
      is_nil(temperature) -> nil
      restricted_temperature_model?(model) and reasoning_effort(reasoning) != "none" -> nil
      true -> temperature
    end
  end

  @doc """
  Returns whether Chat Completions should send `max_tokens` as
  `max_completion_tokens` for this model family.
  """
  @spec completion_tokens_field_model?(String.t() | nil) :: boolean()
  def completion_tokens_field_model?(model) when is_binary(model) do
    normalized = String.downcase(model)

    String.starts_with?(normalized, "gpt-5") or gpt6?(normalized) or
      String.starts_with?(normalized, "o")
  end

  def completion_tokens_field_model?(_model), do: false

  @doc false
  def request_profile(%{model: configured, profile: %Profile{provider: :openai}}, requested)
      when is_binary(requested) and configured != requested do
    case ProfileRegistry.fetch(:openai, requested) do
      {:ok, profile} -> profile
      {:error, _error} -> nil
    end
  end

  def request_profile(%{profile: profile}, _requested), do: profile

  @doc false
  def validate_chat_api(%Profile{provider: :openai, extra: %{api_family: :images}} = profile, api) do
    {:error,
     Error.new(:unsupported_model, "This OpenAI model uses the Images API", %{
       model: profile.id,
       api: api,
       alternative_api: :images
     })}
  end

  def validate_chat_api(
        %Profile{provider: :openai, responses_api: true, chat_completions_api: false} = profile,
        :chat_completions
      ) do
    {:error,
     Error.new(:unsupported_model, "This OpenAI model uses the Responses API", %{
       model: profile.id,
       api: :chat_completions,
       alternative_api: :responses
     })}
  end

  def validate_chat_api(_profile, _api), do: :ok

  @doc false
  def responses_tools_only?(model) when is_binary(model),
    do: String.downcase(model) in ["gpt-6.1-terra" | @gpt6_reasoning_required]

  def responses_tools_only?(_model), do: false

  @doc false
  def gpt6?(model) when is_binary(model),
    do: String.downcase(model) in @gpt6_models

  def gpt6?(_model), do: false

  @doc false
  def gpt62?(model) when is_binary(model), do: String.downcase(model) in @gpt62_models
  def gpt62?(_model), do: false

  @doc false
  def gpt63?(model) when is_binary(model), do: String.downcase(model) in @gpt63_models
  def gpt63?(_model), do: false

  @doc false
  def validate_service_tier(model, tier) do
    cond do
      gpt62?(model) and tier in ["flex", :flex] ->
        service_tier_error(model, tier, "GPT-6.2 and later models do not support Flex processing")

      gpt63?(model) and tier in ["ultrafast", :ultrafast] ->
        service_tier_error(model, tier, "GPT-6.3 Astra does not support Ultrafast mode")

      true ->
        :ok
    end
  end

  defp service_tier_error(model, tier, message),
    do: {:error, Error.new(:invalid_model_option, message, %{model: model, service_tier: tier})}

  @doc false
  # GPT-6.3 Astra has no Pro mode, and persistent reasoning replaces a fixed effort.
  def validate_reasoning_mode(model, reasoning) when is_map(reasoning) do
    mode = reasoning["mode"] || reasoning[:mode]
    persistent = get_in(reasoning, ["experimental", "persistent"]) || get_in(reasoning, [:experimental, :persistent])

    cond do
      gpt63?(model) and mode in ["pro", :pro] ->
        {:error,
         Error.new(:invalid_model_option, "GPT-6.3 Astra does not support Pro reasoning mode", %{
           model: model,
           reasoning_mode: mode
         })}

      not is_nil(persistent) and not is_nil(reasoning_effort(reasoning)) ->
        {:error,
         Error.new(:invalid_model_option, "Persistent reasoning cannot be combined with a reasoning effort", %{
           model: model,
           reasoning_effort: reasoning_effort(reasoning)
         })}

      true ->
        :ok
    end
  end

  def validate_reasoning_mode(_model, _reasoning), do: :ok

  @doc false
  def gpt6_sol_or_luna?(model) when is_binary(model),
    do: String.downcase(model) in ["gpt-6-sol", "gpt-6-luna"]

  def gpt6_sol_or_luna?(_model), do: false

  @doc false
  def none_reasoning?(reasoning), do: reasoning_effort(reasoning) == "none"

  @doc false
  def validate_gpt6_effort(model, reasoning, requested_effort) do
    efforts = [:low, :medium, :high, :xhigh, :max]

    supported =
      cond do
        gpt6_optional_reasoning?(model) -> [:none | efforts]
        is_binary(model) and String.downcase(model) in @gpt6_reasoning_required -> efforts
        true -> nil
      end

    if is_nil(supported) or reasoning_effort(reasoning) in [nil | Enum.map(supported, &Atom.to_string/1)] do
      :ok
    else
      {:error,
       Error.new(:invalid_model_option, "GPT-6 reasoning effort is not supported by this model", %{
         model: model,
         reasoning_effort: requested_effort,
         supported: supported
       })}
    end
  end

  @doc false
  def validate_gpt6_sampling(model, reasoning, params) do
    if params != [] and gpt6_optional_reasoning?(model) and not none_reasoning?(reasoning) do
      {:error,
       Error.new(:invalid_model_option, "GPT-6 sampling controls require reasoning effort none", %{
         model: model,
         params: params,
         expected_reasoning_effort: :none
       })}
    else
      :ok
    end
  end

  @doc false
  # Checks a reasoning effort against the model profile's list of efforts, on
  # OpenAI and xAI models whose profile has one.
  @spec validate_reasoning_effort(BeamWeaver.Models.Profile.t() | nil, term()) ::
          :ok | {:error, BeamWeaver.Core.Error.t()}
  def validate_reasoning_effort(
        %{provider: provider, reasoning_effort_levels: [_ | _] = efforts} = profile,
        reasoning
      )
      when provider in [:openai, :xai] do
    effort = reasoning_effort(reasoning)

    if is_nil(effort) or effort in Enum.map(efforts, &to_string/1) do
      :ok
    else
      {:error,
       Error.new(:unsupported_model_param, "#{profile.id} does not take reasoning effort #{effort}", %{
         provider: provider,
         model: profile.id,
         params: [:reasoning_effort],
         value: effort,
         supported: efforts
       })}
    end
  end

  def validate_reasoning_effort(_profile, _reasoning), do: :ok

  defp gpt6_optional_reasoning?(model) when is_binary(model),
    do: String.downcase(model) in @gpt6_optional_reasoning

  defp gpt6_optional_reasoning?(_model), do: false

  defp o1_model?(model) when is_binary(model) do
    model
    |> String.downcase()
    |> String.starts_with?("o1")
  end

  defp o1_model?(_model), do: false

  defp restricted_temperature_model?(model) when is_binary(model) do
    normalized = String.downcase(model)

    String.starts_with?(normalized, "gpt-5") or gpt6?(normalized)
  end

  defp restricted_temperature_model?(_model), do: false

  defp reasoning_effort(%{"effort" => nil}), do: nil
  defp reasoning_effort(%{"effort" => effort}) when is_atom(effort), do: Atom.to_string(effort)
  defp reasoning_effort(%{"effort" => effort}) when is_binary(effort), do: effort
  defp reasoning_effort(%{effort: nil}), do: nil
  defp reasoning_effort(%{effort: effort}) when is_atom(effort), do: Atom.to_string(effort)
  defp reasoning_effort(%{effort: effort}) when is_binary(effort), do: effort
  defp reasoning_effort(nil), do: nil
  defp reasoning_effort(effort) when is_atom(effort), do: Atom.to_string(effort)
  defp reasoning_effort(effort) when is_binary(effort), do: effort
  defp reasoning_effort(_reasoning), do: nil
end
