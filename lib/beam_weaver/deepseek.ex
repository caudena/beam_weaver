defmodule BeamWeaver.DeepSeek do
  @moduledoc ~S"""
  Chat Completions and stateless Responses, plus native client operations.

  Constructors return configured values; invocation makes the provider request.
  Load credentials into `config :beam_weaver, :deepseek` in your application's
  runtime configuration. Explicit connection options override configured defaults.
  See the [DeepSeek guide](providers/deepseek.md) for an executed request, endpoint
  choices, supported options and account/resource requirements.

  Native tool helpers construct declarations. Hosted tools execute at the provider;
  client actions require an application executor. Keep full returned messages
  for continuation and inspect outcomes rather than HTTP success alone.
  """

  alias BeamWeaver.Config
  alias BeamWeaver.DeepSeek.ChatModel
  alias BeamWeaver.DeepSeek.ResponsesModel
  alias BeamWeaver.DeepSeek.Tools
  alias BeamWeaver.Provider.ChatModel.Options, as: ChatOptions

  @default_base_url "https://api.deepseek.com"

  @doc "Builds the default DeepSeek Chat Completions model."
  @spec chat_model(keyword() | map()) :: ChatModel.t()
  def chat_model(opts \\ []) do
    opts
    |> provider_opts()
    |> ChatModel.new()
  end

  @doc "Builds an explicit DeepSeek Chat Completions model."
  @spec chat_completions_model(keyword() | map()) :: ChatModel.t()
  def chat_completions_model(opts \\ []), do: chat_model(opts)

  @doc "Builds an explicit DeepSeek Responses API model."
  @spec responses_model(keyword() | map()) :: ResponsesModel.t()
  def responses_model(opts \\ []) do
    opts
    |> provider_opts()
    |> ResponsesModel.new()
  end

  @doc "Returns DeepSeek tool declaration helpers."
  @spec tools() :: module()
  def tools, do: Tools

  @weekdays ~w(Monday Tuesday Wednesday Thursday Friday Saturday Sunday)

  @doc """
  Builds a `latest_reminder` message, which tells the model the date and the
  user's location, platform and language, as DeepSeek Chat does.

  Put it directly before the user message it belongs to. Chat Completions
  takes it; Responses does not. Keep the reminders of earlier turns in the
  history, which keeps the conversation's cache prefix stable.

  Options: `location:` (may be empty), `platform:` (`"Web"`, the default, or
  `"App"`), `language:` (the language's name in that language, `"English"` by
  default) and `weekday:`, the weekday of `date` written in that language. In
  English the weekday is derived from a `Date`.

      BeamWeaver.DeepSeek.latest_reminder(~D[2026-11-11], location: "Singapore")
  """
  @spec latest_reminder(Date.t() | String.t(), keyword()) :: BeamWeaver.Core.Message.t()
  def latest_reminder(date, opts \\ []) do
    language = Keyword.get(opts, :language, "English")
    platform = opts |> Keyword.get(:platform, "Web") |> to_string()

    weekday =
      case {Keyword.get(opts, :weekday), date, language} do
        {nil, %Date{} = date, "English"} -> Enum.at(@weekdays, Date.day_of_week(date) - 1)
        {nil, _date, _language} -> raise ArgumentError, "latest_reminder needs weekday: written in #{language}"
        {weekday, _date, _language} -> to_string(weekday)
      end

    if platform not in ["Web", "App"], do: raise(ArgumentError, "latest_reminder platform is \"Web\" or \"App\"")

    content = Enum.join([to_string(date), weekday, Keyword.get(opts, :location, ""), platform, language], ",")
    BeamWeaver.Core.Message.system(content, metadata: %{deepseek_role: "latest_reminder"})
  end

  defp provider_opts(opts) do
    opts
    |> ChatOptions.keyword_options()
    |> Keyword.delete(:api)
    |> Keyword.put_new(:api_key, Config.get([:deepseek, :api_key]))
    |> Keyword.put_new_lazy(:base_url, fn -> Config.get([:deepseek, :base_url], @default_base_url) end)
  end
end
