defmodule BeamWeaver.Models.ProfileRegistry.TypeSafe do
  @moduledoc false
  alias BeamWeaver.Core.Error
  alias BeamWeaver.Models.Profile

  # Source: https://docs.typesafe.ai/models, verified 2026-12-19.
  @known ["jev-1.16.0", "jev-1.14.0", "jev-1.13.0", "jev-latest", "jev-preview"]
  @aliases %{"jev-latest" => "jev-1.14.0", "jev-preview" => "jev-1.16.0"}
  @release_dates %{"jev-1.16.0" => "2026-12-16", "jev-1.14.0" => "2026-10-14"}
  @box_models ["jev-1.16.0", "jev-1.14.0"]

  # Jev 1.16 launched at half price. The standard rate applies from 2027.
  @jev_1_16_pricing %{
    input_price_per_mtok: 0.021,
    promotional_pricing_through: "2026-12-31T23:59:59Z",
    regular_input_price_per_mtok: 0.042,
    pricing_history: [
      %{effective_at: nil, input_price_per_mtok: 0.021},
      %{effective_at: "2027-01-01T00:00:00Z", input_price_per_mtok: 0.042}
    ],
    # LTSafe: TypeSafe guarantees the model through this date and gives a
    # year's notice before retiring it.
    long_term_support: %{through: "2028-12-16", retirement_notice_months: 12}
  }
  def profiles, do: Enum.map(@known, &profile/1)

  def resolve("jev-" <> suffix = id) when suffix != "", do: {:ok, profile(id)}
  def resolve(id), do: {:error, Error.new(:invalid_model, "unsupported TypeSafe model identifier", %{model: id})}

  defp profile(id) do
    known? = id in @known
    canonical = @aliases[id] || id

    extra = %{
      model_kind: :decision,
      primitives: primitives(canonical),
      source: "https://docs.typesafe.ai/models",
      verified_at: "2026-12-19",
      pricing_last_checked: "2026-12-19",
      pricing_source_url: "https://docs.typesafe.ai/models"
    }

    extra =
      if known?,
        do:
          Map.merge(extra, %{
            state_plus_longest_question_tokens: 32_000,
            long_context_tokens: 262_144,
            image_input_opt_in: true,
            input_price_per_mtok: 0.042,
            output_price_per_mtok: 0.0,
            # `https://api.us.typesafe.ai` keeps processing in the United States
            # at 1.1 times the model's rate.
            regional_processing_multiplier: 1.1,
            regional_endpoints: %{us: "https://api.us.typesafe.ai"}
          }),
        else: Map.put(extra, :unknown, true)

    extra = if canonical == "jev-1.16.0", do: Map.merge(extra, @jev_1_16_pricing), else: extra

    extra = if canonical = @aliases[id], do: Map.put(extra, :alias_of, canonical), else: extra

    Profile.new(
      provider: :typesafe,
      id: id,
      name: id,
      last_updated: "2026-12-19",
      release_date: @release_dates[id],
      text_outputs: false,
      decision_outputs: true,
      temperature: false,
      usage_metadata: true,
      max_input_tokens: if(known?, do: 64_000),
      supported_params: [:model, :state, :questions],
      supported_params_by_api: %{system_one: [:model, :state, :questions]},
      extra: extra
    )
  end

  defp primitives(id) when id in @box_models, do: [:choice, :score, :noul, :box]
  defp primitives(_), do: [:choice, :score, :noul]
end
