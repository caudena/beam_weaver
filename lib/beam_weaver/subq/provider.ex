defmodule BeamWeaver.SubQ.Provider do
  @moduledoc false
  @behaviour BeamWeaver.Provider.Adapter

  alias BeamWeaver.Core.Error
  alias BeamWeaver.Models.ProfileRegistry.SubQ, as: Profiles
  alias BeamWeaver.SubQ.{ChatModel, DecisionModel}

  @impl true
  def provider, do: :subq
  @impl true
  defdelegate profiles(), to: Profiles
  @impl true
  defdelegate profile(id), to: Profiles, as: :resolve
  @impl true
  defdelegate default_model(kind), to: Profiles

  @impl true
  def chat_model(opts) do
    with :ok <- check_model(opts[:model] || default_model(:chat), :chat) do
      if opts[:api] in [nil, :chat_completions, "chat_completions"],
        do: {:ok, ChatModel},
        else: {:error, Error.new(:invalid_provider_option, "SubQ chat uses Chat Completions", %{api: opts[:api]})}
    end
  end

  @impl true
  def decision_model(opts) do
    with :ok <- check_model(opts[:model] || default_model(:decision), :decision), do: {:ok, DecisionModel}
  end

  def check_model(id, kind) do
    with {:ok, profile} <- profile(id) do
      model_kind = if profile.decision_outputs, do: :decision, else: :chat

      if model_kind == kind do
        :ok
      else
        {:error, Error.new(:unsupported_feature, "#{id} is a #{model_kind} model", %{provider: :subq, model: id})}
      end
    end
  end
end
