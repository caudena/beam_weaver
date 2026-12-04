defmodule BeamWeaver.SubQ do
  @moduledoc "SubQ Savant chat and Snap typed decisions. See the [SubQ guide](providers/subq.md)."

  alias BeamWeaver.Config
  alias BeamWeaver.Provider.ChatModel.Options
  alias BeamWeaver.Provider.OpenAICompatibleClient, as: Compat
  alias BeamWeaver.SubQ.Provider

  defdelegate chat_model(opts \\ []), to: BeamWeaver.SubQ.ChatModel, as: :new
  defdelegate decision_model(opts \\ []), to: BeamWeaver.SubQ.DecisionModel, as: :new

  @doc false
  def model_options(opts, kind, path) do
    opts = Options.keyword_options(opts)
    id = Keyword.get(opts, :model, Provider.default_model(kind))

    case Provider.check_model(id, kind) do
      :ok -> opts |> connection(path) |> Keyword.put(:profile, Options.profile_option(opts, :subq, id))
      {:error, error} -> raise ArgumentError, error.message
    end
  end

  @doc false
  def connection(opts, path) do
    opts
    |> Keyword.put_new_lazy(:api_key, fn -> Config.get([:subq, :api_key]) end)
    |> Compat.put_endpoint(:endpoint, :subq, "https://api.subq.ai/v1", path)
    |> Keyword.delete(:base_url)
  end
end
