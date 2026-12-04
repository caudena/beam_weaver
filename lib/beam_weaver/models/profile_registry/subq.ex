defmodule BeamWeaver.Models.ProfileRegistry.SubQ do
  @moduledoc false

  alias BeamWeaver.Core.Error
  alias BeamWeaver.Models.Profile

  @savant ~w(subq-savant-1.4 subq-savant-latest)
  @snap ~w(subq-snap-1.3 subq-snap-latest)
  @source "https://docs.subq.ai/using-the-api/models/"
  @chat_params ~w(max_tokens reasoning_effort temperature top_p presence_penalty frequency_penalty metadata stop seed
                  response_format structured_output tools tool_choice stream stream_options)a

  @savant_profile %Profile{
    provider: :subq,
    name: "SubQ Savant",
    status: :preview,
    context_limit_kind: :shared_input_output,
    max_context_tokens: 4_000_000,
    max_input_tokens: 4_000_000,
    chat_completions_api: true,
    image_inputs: true,
    pdf_inputs: true,
    reasoning_output: true,
    reasoning_effort_levels: [:low, :high, :max],
    reasoning_effort_default: :high,
    streaming: true,
    tool_calling: true,
    tool_call_streaming: true,
    tool_choice: true,
    structured_output: true,
    usage_metadata: true,
    temperature: false,
    supported_params: @chat_params,
    supported_params_by_api: %{chat_completions: @chat_params},
    extra: %{
      pricing_source_url: @source,
      pricing_last_checked: "2026-12-03",
      source: @source,
      input_price_per_mtok: 0.10,
      cached_input_price_per_mtok: 0.01,
      output_price_per_mtok: 0.50
    }
  }

  @snap_profile %Profile{
    provider: :subq,
    name: "SubQ Snap",
    status: :active,
    max_input_tokens: 393_216,
    text_outputs: false,
    decision_outputs: true,
    image_inputs: true,
    temperature: false,
    usage_metadata: true,
    supported_params: [:model, :state, :questions, :images],
    extra: %{
      model_kind: :decision,
      pricing_source_url: @source,
      pricing_last_checked: "2026-12-03",
      primitives: [:noul, :choice, :score],
      source: @source,
      input_price_per_mtok: 0.04,
      image_input_price_per_mtok: 0.08,
      output_price_per_mtok: 0.0
    }
  }

  @profiles for {ids, profile} <- [{@savant, @savant_profile}, {@snap, @snap_profile}],
                id <- ids,
                into: %{},
                do: {id, %{profile | id: id}}

  def profiles, do: Map.values(@profiles)
  def default_model(:chat), do: hd(@savant)
  def default_model(:decision), do: "subq-snap-latest"
  def default_model(_), do: nil

  def resolve(id) do
    case @profiles do
      %{^id => profile} -> {:ok, profile}
      _ -> {:error, Error.new(:invalid_model, "unknown SubQ model", %{provider: :subq, model: id})}
    end
  end
end
