defmodule BeamWeaver.Models.UsageCostTest do
  use ExUnit.Case, async: true

  alias BeamWeaver.Models.{Profile, ProfileRegistry, UsageCost}

  test "Anthropic Cyber program models use the published token rates, including both cache TTLs" do
    usage = %{
      "input_tokens" => 100,
      "output_tokens" => 10,
      "cache_read_input_tokens" => 50,
      "cache_creation_input_tokens" => 30,
      "cache_creation" => %{"ephemeral_5m_input_tokens" => 10, "ephemeral_1h_input_tokens" => 20}
    }

    for {id, input, output, cached, five_min, one_hour} <- [
          {"claude-mythos-5-2", 8, 40, 0.20, 10, 16},
          {"claude-mythos-5-1", 10, 50, 0.25, 12.5, 20},
          {"claude-opus-5-6", 4, 20, 0.20, 5, 8},
          {"claude-opus-5-5", 4, 20, 0.20, 5, 8},
          {"claude-sonnet-5-6", 2, 10, 0.10, 2.5, 4},
          {"claude-sonnet-5-5", 2, 10, 0.10, 2.5, 4},
          {"claude-opus-5", 5, 25, 0.50, 6.25, 10},
          {"claude-opus-4-8", 5, 25, 0.50, 6.25, 10},
          {"claude-opus-4-7", 5, 25, 0.50, 6.25, 10},
          {"claude-sonnet-5", 2, 10, 0.20, 2.5, 4}
        ] do
      {:ok, profile} = ProfileRegistry.fetch(:anthropic, id)
      cost = UsageCost.calculate(profile, usage)
      normalized = BeamWeaver.Anthropic.Messages.usage_metadata(usage)
      assert UsageCost.calculate(profile, normalized) == cost
      assert_in_delta cost.input_cost_details.uncached, 100 * input / 1_000_000, 1.0e-12
      assert_in_delta cost.input_cost_details.cache_read, 50 * cached / 1_000_000, 1.0e-12
      assert_in_delta cost.input_cost_details.cache_write_5m_tokens, 10 * five_min / 1_000_000, 1.0e-12
      assert_in_delta cost.input_cost_details.cache_write_1h_tokens, 20 * one_hour / 1_000_000, 1.0e-12
      assert_in_delta cost.output_cost, 10 * output / 1_000_000, 1.0e-12

      assert_in_delta UsageCost.calculate(profile, usage, inference_geo: :us).total_cost,
                      cost.total_cost * 1.1,
                      1.0e-12
    end
  end

  test "Anthropic pricing uses billed speed and batch tier, and only applies US pricing for a US routing constraint" do
    {:ok, profile} = ProfileRegistry.fetch(:anthropic, "claude-mythos-5-2")
    usage = %{"input_tokens" => 100, "output_tokens" => 10, "cache_read_input_tokens" => 50, "inference_geo" => "us"}
    standard = UsageCost.calculate(profile, usage).total_cost
    assert_in_delta standard, 0.00121, 1.0e-12

    assert_in_delta UsageCost.calculate(profile, Map.put(usage, "speed", "fast"), inference_geo: :us).total_cost,
                    standard * 2 * 1.1,
                    1.0e-12

    assert_in_delta UsageCost.calculate(profile, Map.put(usage, "service_tier", "batch")).total_cost,
                    standard * 0.5,
                    1.0e-12
  end

  test "serialized normalized Anthropic usage keeps cache details when compaction iterations are present" do
    {:ok, profile} = ProfileRegistry.fetch(:anthropic, "claude-mythos-5-2")

    usage = %{
      "input_tokens" => 100,
      "output_tokens" => 10,
      "cache_read_input_tokens" => 50,
      "iterations" => [%{"type" => "compaction", "input_tokens" => 1, "output_tokens" => 1}]
    }

    normalized = BeamWeaver.Anthropic.Messages.usage_metadata(usage)
    persisted = normalized |> BeamWeaver.JSON.encode!() |> BeamWeaver.JSON.decode!()
    assert UsageCost.calculate(profile, persisted) == UsageCost.calculate(profile, usage)
  end

  test "Daybreak selections use the rates of each named model" do
    usage = %{input_tokens: 1000, cached_tokens: 250, output_tokens: 10}

    for {id, input, cached, output} <- [
          {"gpt-6.3-astra", 8.0, 0.4, 40.0},
          {"gpt-6.2-sol", 2.0, 0.1, 10.0},
          {"gpt-6.2-astra", 8.0, 0.4, 40.0},
          {"gpt-5.6-sol", 5.0, 0.5, 30.0},
          {"gpt-5.6-cyber", 12.5, 1.25, 75.0},
          {"gpt-6-cyber", 20.0, 2.0, 100.0}
        ] do
      {:ok, profile} = ProfileRegistry.fetch(:openai, id)
      cost = UsageCost.calculate(profile, usage)
      assert_in_delta cost.total_cost, (750 * input + 250 * cached + 10 * output) / 1_000_000, 1.0e-12
    end

    {:ok, sol} = ProfileRegistry.fetch(:openai, "gpt-5.6-sol")
    assert_in_delta UsageCost.calculate(sol, %{input_tokens: 272_000}).total_cost, 1.36, 1.0e-12
    assert_in_delta UsageCost.calculate(sol, %{input_tokens: 272_001}).total_cost, 2.72001, 1.0e-12

    assert_in_delta UsageCost.calculate(sol, %{input_tokens: 1000}, at: ~U[2026-10-15 12:00:00Z]).total_cost,
                    0.004,
                    1.0e-12

    {:ok, cyber} = ProfileRegistry.fetch(:openai, "gpt-6-cyber")

    {:ok, cyber_56} = ProfileRegistry.fetch(:openai, "gpt-5.6-cyber")

    assert_in_delta UsageCost.calculate(cyber_56, %{input_tokens: 272_001, output_tokens: 1}).total_cost,
                    (272_001 * 25 + 112.5) / 1_000_000,
                    1.0e-12

    cost =
      UsageCost.calculate(cyber, %{input_tokens: 300_000, cache_write_30m_tokens: 1000, cache_write_12h_tokens: 2000})

    assert_in_delta cost.input_cost_details.cache_write_30m_tokens, 0.05, 1.0e-12
    assert_in_delta cost.input_cost_details.cache_write_12h_tokens, 0.20, 1.0e-12
  end

  @profile Profile.new(%{
             provider: :test,
             id: "priced-model",
             extra: %{
               input_price_per_mtok: 2.0,
               cached_input_price_per_mtok: 0.5,
               output_price_per_mtok: 4.0
             }
           })

  test "derives uncached input from total input and cached tokens" do
    costs =
      UsageCost.calculate(@profile, %{
        input_tokens: 100,
        output_tokens: 20,
        input_token_details: %{cache_read: 40},
        output_token_details: %{reasoning: 15}
      })

    assert_in_delta costs.input_cost_details.uncached, 0.00012, 1.0e-12
    assert_in_delta costs.input_cost_details.cache_read, 0.00002, 1.0e-12
    assert_in_delta costs.input_cost, 0.00014, 1.0e-12
    assert_in_delta costs.output_cost, 0.00008, 1.0e-12
    assert_in_delta costs.total_cost, 0.00022, 1.0e-12
    assert costs.output_cost_details == %{text: costs.output_cost}
  end

  test "prefers explicit cache hit and miss counts without billing reasoning twice" do
    costs =
      UsageCost.calculate(@profile, %{
        "prompt_tokens" => 100,
        "completion_tokens" => 20,
        "prompt_cache_hit_tokens" => 30,
        "prompt_cache_miss_tokens" => 10,
        "completion_tokens_details" => %{"reasoning_tokens" => 20}
      })

    assert_in_delta costs.input_cost_details.uncached, 0.00002, 1.0e-12
    assert_in_delta costs.input_cost_details.cache_read, 0.000015, 1.0e-12
    assert_in_delta costs.output_cost, 0.00008, 1.0e-12
    assert_in_delta costs.total_cost, 0.000115, 1.0e-12
  end

  test "uses the normal input rate when a profile has no cached-input rate" do
    profile = %{
      extra: %{
        input_price_per_mtok: 1.0,
        output_price_per_mtok: 3.0
      }
    }

    costs =
      UsageCost.calculate(profile, %{
        prompt_tokens: 10,
        completion_tokens: 2,
        prompt_tokens_details: %{cached_tokens: 4}
      })

    assert_in_delta costs.input_cost, 0.00001, 1.0e-12
    assert_in_delta costs.output_cost, 0.000006, 1.0e-12
  end

  test "prices cache writes by TTL without billing them as uncached input" do
    profile = %{
      input_price_per_mtok: 2.0,
      cached_input_price_per_mtok: 0.5,
      cache_write_5m_price_per_mtok: 2.5,
      cache_write_1h_price_per_mtok: 4.0,
      cache_write_30m_price_per_mtok: 3.0,
      output_price_per_mtok: 4.0
    }

    costs =
      UsageCost.calculate(profile, %{
        input_tokens: 100,
        output_tokens: 10,
        input_token_details: %{
          cache_read: 20,
          cache_write_5m_tokens: 10,
          cache_write_1h_tokens: 5,
          cache_write_30m_tokens: 5
        }
      })

    assert_in_delta costs.input_cost_details.uncached, 0.00012, 1.0e-12
    assert_in_delta costs.input_cost_details.cache_read, 0.00001, 1.0e-12
    assert_in_delta costs.input_cost_details.cache_write_5m_tokens, 0.000025, 1.0e-12
    assert_in_delta costs.input_cost_details.cache_write_1h_tokens, 0.00002, 1.0e-12
    assert_in_delta costs.input_cost_details.cache_write_30m_tokens, 0.000015, 1.0e-12
    assert_in_delta costs.input_cost, 0.00019, 1.0e-12
    assert_in_delta costs.output_cost, 0.00004, 1.0e-12
    assert_in_delta costs.total_cost, 0.00023, 1.0e-12
  end

  test "maps a generic cache-write count to the profile's default priced TTL" do
    openai = %{
      input_price_per_mtok: 2.0,
      cache_write_30m_price_per_mtok: 2.5,
      output_price_per_mtok: 4.0
    }

    openai_costs =
      UsageCost.calculate(openai, %{
        input_tokens: 100,
        output_tokens: 0,
        input_token_details: %{cache_write: 20}
      })

    assert_in_delta openai_costs.input_cost_details.uncached, 0.00016, 1.0e-12
    assert_in_delta openai_costs.input_cost_details.cache_write_30m_tokens, 0.00005, 1.0e-12

    anthropic = %{
      input_price_per_mtok: 2.0,
      cache_write_5m_price_per_mtok: 2.5,
      cache_write_1h_price_per_mtok: 4.0,
      output_price_per_mtok: 4.0
    }

    anthropic_costs =
      UsageCost.calculate(anthropic, %{
        input_tokens: 100,
        output_tokens: 0,
        input_token_details: %{cache_creation: 20}
      })

    assert_in_delta anthropic_costs.input_cost_details.uncached, 0.00016, 1.0e-12
    assert_in_delta anthropic_costs.input_cost_details.cache_write_5m_tokens, 0.00005, 1.0e-12
  end

  test "returns nil when canonical profile pricing is unavailable" do
    assert UsageCost.calculate(Profile.new(%{provider: :test, id: "free"}), %{input_tokens: 10}) == nil
    assert UsageCost.calculate(nil, %{input_tokens: 10}) == nil
  end

  test "input-only models price input without requiring output usage" do
    profile =
      Profile.new(provider: :fake, id: "input-only", extra: %{input_price_per_mtok: 3.0, output_price_per_mtok: 0.0})

    assert_in_delta UsageCost.calculate(profile, %{input_tokens: 20}).total_cost, 0.00006, 1.0e-12
  end

  test "higher-context rates honor inclusive and exclusive prompt thresholds" do
    profile =
      Map.merge(@profile.extra, %{
        higher_context_pricing_threshold_tokens: 10,
        higher_context_input_price_per_mtok: 6.0,
        higher_context_cached_input_price_per_mtok: 1.5,
        higher_context_output_price_per_mtok: 12.0
      })

    usage = %{input_tokens: 10, cached_tokens: 3, output_tokens: 2}
    assert_in_delta UsageCost.calculate(profile, usage).total_cost, 0.0000235, 1.0e-12
    assert_in_delta UsageCost.calculate(profile, %{usage | input_tokens: 11}).total_cost, 0.0000765, 1.0e-12
    inclusive = Map.put(profile, :higher_context_threshold_inclusive, true)
    assert_in_delta UsageCost.calculate(inclusive, %{usage | input_tokens: 9}).total_cost, 0.0000215, 1.0e-12
    assert_in_delta UsageCost.calculate(inclusive, usage).total_cost, 0.0000705, 1.0e-12
  end

  test "higher-context multipliers cover cached input and cache writes as well as output" do
    profile =
      Map.merge(@profile.extra, %{
        cache_write_30m_price_per_mtok: 3.0,
        higher_context_pricing_threshold_tokens: 10,
        higher_context_input_multiplier: 2.0,
        higher_context_output_multiplier: 1.5
      })

    usage = %{input_tokens: 10, cached_tokens: 3, cache_write_30m_tokens: 2, output_tokens: 2}
    assert_in_delta UsageCost.calculate(profile, usage).total_cost, 0.0000255, 1.0e-12
    assert_in_delta UsageCost.calculate(profile, %{usage | input_tokens: 11}).total_cost, 0.000051, 1.0e-12
  end

  test "normalized cache reads and writes count toward the prompt tier, output does not" do
    profile =
      Map.merge(@profile.extra, %{
        cache_write_5m_price_per_mtok: 2.5,
        cache_write_1h_price_per_mtok: 4.0,
        long_context_pricing: %{
          threshold_tokens: 100,
          input_price_per_mtok: 6.0,
          cached_input_price_per_mtok: 1.5,
          cache_write_5m_price_per_mtok: 7.5,
          cache_write_1h_price_per_mtok: 12.0,
          output_price_per_mtok: 12.0
        }
      })

    usage =
      BeamWeaver.Anthropic.Messages.usage_metadata(%{
        "input_tokens" => 1,
        "cache_read_input_tokens" => 90,
        "cache_creation_input_tokens" => 10,
        "cache_creation" => %{"ephemeral_5m_input_tokens" => 6, "ephemeral_1h_input_tokens" => 4},
        "output_tokens" => 2
      })

    assert_in_delta UsageCost.calculate(profile, usage).total_cost, 0.000258, 1.0e-12
    assert_in_delta UsageCost.calculate(profile, %{usage | input_tokens: 100}).total_cost, 0.000084, 1.0e-12
    assert UsageCost.calculate(profile, %{input_tokens: 1, output_tokens: 1_000_000}).output_cost == 4.0
  end

  test "dated pricing history overrides profile defaults" do
    profile = %{
      input_price_per_mtok: 1.0,
      output_price_per_mtok: 2.0,
      pricing_history: [
        %{effective_at: nil, input_price_per_mtok: 3.0, output_price_per_mtok: 4.0},
        %{effective_at: "2026-09-10T04:00:00Z", input_price_per_mtok: 1.0, output_price_per_mtok: 2.0}
      ]
    }

    usage = %{input_tokens: 1_000_000, output_tokens: 1_000_000}
    assert UsageCost.calculate(profile, usage, at: ~U[2026-09-10 03:59:59Z]).total_cost == 7.0
    assert UsageCost.calculate(profile, usage, at: ~U[2026-09-10 04:00:00Z]).total_cost == 3.0
    assert UsageCost.calculate(profile, usage).total_cost == 3.0
  end

  test "OpenAI usage prices 30 minute and 12 hour cache writes separately" do
    assert {:ok, profile} = BeamWeaver.Models.ProfileRegistry.fetch(:openai, "gpt-6.1-terra")

    raw = %{
      "input_tokens" => 100_000,
      "output_tokens" => 0,
      "input_tokens_details" => %{
        "cached_tokens" => 10_000,
        "cache_write_tokens" => 70_000,
        "cache_write_tokens_details" => %{"ttl_30m_tokens" => 30_000, "ttl_12h_tokens" => 40_000}
      }
    }

    normalized = BeamWeaver.OpenAI.MessageParts.usage_metadata(raw, :responses)
    assert normalized.input_token_details.cache_write_12h == 40_000

    for usage <- [raw, normalized] do
      cost = UsageCost.calculate(profile, usage)
      assert_in_delta cost.input_cost_details.cache_write_30m_tokens, 0.0375, 1.0e-9
      assert_in_delta cost.input_cost_details.cache_write_12h_tokens, 0.10, 1.0e-9
      assert_in_delta cost.total_cost, 0.158, 1.0e-9
    end
  end

  test "Carbon uses introductory and regular rates on either side of December 1" do
    usage = %{input_tokens: 1_000_000, output_tokens: 100_000, input_token_details: %{cache_read: 200_000}}

    for id <- ["gemini-4-carbon"] do
      assert {:ok, profile} = BeamWeaver.Models.ProfileRegistry.fetch(:google, id)
      assert_in_delta UsageCost.calculate(profile, usage, at: ~U[2026-11-30 23:59:59Z]).total_cost, 2.62, 1.0e-9
      assert_in_delta UsageCost.calculate(profile, usage, at: ~U[2026-12-01 00:00:00Z]).total_cost, 5.24, 1.0e-9
    end
  end

  test "Hydrogen and Neon retain their model-specific rates after the Argon and Carbon promotion" do
    for {id, cost} <- [{"gemini-4-hydrogen", 1.965}, {"gemini-4-neon", 3.93}] do
      assert {:ok, profile} = BeamWeaver.Models.ProfileRegistry.fetch(:google, id)
      usage = %{input_tokens: 1_000_000, output_tokens: 100_000, input_token_details: %{cache_read: 200_000}}
      assert_in_delta UsageCost.calculate(profile, usage, at: ~U[2026-12-01 00:00:00Z]).total_cost, cost, 1.0e-9
    end
  end

  test "GPT-6.2 long-context prices cover all input, cache write and output tokens" do
    for {id, short, long} <- [
          {"gpt-6.3-astra", 6.244, 10.488016},
          {"gpt-6.2-astra", 6.244, 10.488016},
          {"gpt-6.2-sol", 1.561, 2.622004}
        ] do
      assert {:ok, profile} = BeamWeaver.Models.ProfileRegistry.fetch(:openai, id)

      usage = %{
        input_tokens: 272_000,
        output_tokens: 100_000,
        input_token_details: %{cache_read: 20_000, cache_write_30m: 50_000, cache_write_12h: 10_000}
      }

      assert_in_delta UsageCost.calculate(profile, usage).total_cost, short, 1.0e-9
      assert_in_delta UsageCost.calculate(profile, %{usage | input_tokens: 272_001}).total_cost, long, 1.0e-9
    end
  end

  test "selects UTC peak rates with inclusive starts and exclusive ends" do
    profile = %{
      input_price_per_mtok: 1.0,
      cached_input_price_per_mtok: 0.25,
      output_price_per_mtok: 2.0,
      time_based_pricing: %{
        default_mode: :off_peak,
        peak_iso_weekdays: [1, 2, 3, 4, 5],
        peak_windows: [
          %{start_minute: 60, end_minute: 240},
          %{start_minute: 360, end_minute: 600}
        ],
        off_peak: %{
          input_price_per_mtok: 1.0,
          cached_input_price_per_mtok: 0.25,
          output_price_per_mtok: 2.0
        },
        peak: %{
          input_price_per_mtok: 2.0,
          cached_input_price_per_mtok: 0.5,
          output_price_per_mtok: 4.0
        }
      }
    }

    usage = %{input_tokens: 10, cached_tokens: 4, output_tokens: 5}

    for at <- [
          ~U[2026-08-13 01:00:00Z],
          ~U[2026-08-13 03:59:59Z],
          ~U[2026-08-13 06:00:00Z],
          ~U[2026-08-13 09:59:59Z]
        ] do
      costs = UsageCost.calculate(profile, usage, at: at)
      assert_in_delta costs.total_cost, 0.000034, 1.0e-12
    end

    for at <- [
          ~U[2026-08-13 00:59:59Z],
          ~U[2026-08-13 04:00:00Z],
          ~U[2026-08-13 05:59:59Z],
          ~U[2026-08-13 10:00:00Z],
          ~U[2026-08-15 02:00:00Z]
        ] do
      costs = UsageCost.calculate(profile, usage, at: at)
      assert_in_delta costs.total_cost, 0.000017, 1.0e-12
    end
  end

  test "uses canonical off-peak rates when no timestamp is available" do
    profile = %{
      input_price_per_mtok: 1.0,
      output_price_per_mtok: 2.0,
      time_based_pricing: %{
        default_mode: :off_peak,
        peak_windows: [%{start_minute: 0, end_minute: 1_440}],
        peak: %{input_price_per_mtok: 10.0, output_price_per_mtok: 20.0}
      }
    }

    costs = UsageCost.calculate(profile, %{input_tokens: 10, output_tokens: 5})
    assert_in_delta costs.total_cost, 0.00002, 1.0e-12
  end

  test "calculates exact USD micros with one final rounding step" do
    pricing = %{
      schema_version: 1,
      currency: "USD",
      rounding: "half_up",
      dimensions: [
        %{
          name: "input_tokens",
          unit_size: 1_000_000,
          unit_price_usd_micros: 2_000_000
        },
        %{
          name: "cached_input_tokens",
          unit_size: 1_000_000,
          unit_price_usd_micros: 500_000
        },
        %{
          name: "output_tokens",
          unit_size: 1_000_000,
          unit_price_usd_micros: 4_000_000
        }
      ]
    }

    assert {:ok, cost} =
             UsageCost.calculate_usd_micros(pricing, %{
               input_tokens: 100,
               output_tokens: 20,
               input_token_details: %{cache_read: 40}
             })

    assert cost.cost_micros == 220
    assert cost.currency == "USD"

    assert cost.rounding == %{
             rule: "half_up",
             numerator: 220,
             denominator: 1
           }
  end

  test "rejects incomplete usage and invalid exact dimensions" do
    pricing = %{
      schema_version: 1,
      currency: "USD",
      rounding: "half_up",
      dimensions: [%{name: "input_tokens", unit_size: 0, unit_price_usd_micros: 1}]
    }

    valid_pricing = %{
      pricing
      | dimensions: [%{name: "input_tokens", unit_size: 1, unit_price_usd_micros: 1}]
    }

    assert {:error, :invalid_usage} = UsageCost.calculate_usd_micros(valid_pricing, %{})

    assert {:error, :invalid_pricing_dimension} =
             UsageCost.calculate_usd_micros(pricing, %{input_tokens: 1, output_tokens: 1})
  end
end
