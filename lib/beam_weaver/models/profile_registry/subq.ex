defmodule BeamWeaver.Models.ProfileRegistry.SubQ do
  @moduledoc false

  alias BeamWeaver.Core.Error
  alias BeamWeaver.Models.Profile

  @savant ~w(subq-savant-1.4 subq-savant-latest subq-savant-1.5)
  @snap ~w(subq-snap-1.3 subq-snap-latest)
  @source "https://docs.subq.ai/using-the-api/models/"
  @chat_params ~w(max_tokens reasoning_effort temperature top_p presence_penalty frequency_penalty metadata stop seed
                  response_format structured_output tools tool_choice stream stream_options prompt_cache_key)a
  # Every token price is half off until December 27, 2026, 11:59 PM PST. The
  # profiles hold the list prices and `pricing_history` the discounted ones.
  # SubQ does not say when the discount began; it was first seen on December 22 (UTC).
  @promotion %{price_multiplier: 0.5, ends_at: "2026-12-28T08:00:00Z", source: @source}

  @savant_prices %{
    input_price_per_mtok: 0.10,
    image_input_price_per_mtok: 0.20,
    cached_input_price_per_mtok: 0.01,
    output_price_per_mtok: 0.50
  }
  @snap_prices %{input_price_per_mtok: 0.04, image_input_price_per_mtok: 0.08, output_price_per_mtok: 0.0}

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
    extra: %{source: @source, encrypted_reasoning: true}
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
    supported_params: [:model, :state, :questions, :images, :store],
    extra: %{
      model_kind: :decision,
      primitives: [:noul, :choice, :score],
      max_choice_options: 2_500,
      max_questions: 256,
      max_images: 16,
      source: @source
    }
  }

  # List prices, with the discount as a dated price version.
  pricing = fn prices ->
    discounted = Map.new(prices, fn {rate, price} -> {rate, price * @promotion.price_multiplier} end)

    Map.merge(prices, %{
      pricing_source_url: @source,
      pricing_last_checked: "2026-12-22",
      promotional_pricing: @promotion,
      pricing_history: [
        Map.put(prices, :effective_at, nil),
        Map.put(discounted, :effective_at, "2026-12-22T00:00:00Z"),
        Map.put(prices, :effective_at, @promotion.ends_at)
      ]
    })
  end

  models =
    for {ids, profile, prices} <- [{@savant, @savant_profile, @savant_prices}, {@snap, @snap_profile, @snap_prices}],
        id <- ids,
        do: {id, %{profile | id: id, extra: Map.merge(profile.extra, pricing.(prices))}}

  @profiles models |> Map.new() |> put_in(["subq-savant-1.5", Access.key!(:extra), :availability], :early_access)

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
