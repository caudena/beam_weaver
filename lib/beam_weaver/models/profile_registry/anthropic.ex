defmodule BeamWeaver.Models.ProfileRegistry.Anthropic do
  @moduledoc false

  alias BeamWeaver.Models.Profile
  alias BeamWeaver.Models.ProfileRegistry
  alias BeamWeaver.Models.ProfileRegistry.Params

  @anthropic_deprecated_models %{
    "claude-opus-4-5" => %{
      replacement: "claude-opus-5-6",
      deprecated_at: "2026-11-23",
      shutdown_date: "2027-01-22"
    },
    "claude-opus-4-5-20251101" => %{
      replacement: "claude-opus-5-6",
      deprecated_at: "2026-11-23",
      shutdown_date: "2027-01-22"
    },
    # Anthropic has not announced a retirement date for the preview.
    "claude-mythos-preview" => %{replacement: "claude-mythos-5-2", deprecated_at: "2026-06-09"}
  }

  @anthropic_retired_models %{
    "claude-sonnet-4-5" => %{replacement: "claude-sonnet-5-6", shutdown_date: "2026-11-30"},
    "claude-sonnet-4-5-20250929" => %{replacement: "claude-sonnet-5-6", shutdown_date: "2026-11-30"},
    "claude-opus-4" => %{
      replacement: "claude-opus-4-8",
      deprecated_at: "2026-04-14",
      retirement_date: "2026-06-15"
    },
    "claude-opus-4-0" => %{
      replacement: "claude-opus-4-8",
      deprecated_at: "2026-04-14",
      retirement_date: "2026-06-15"
    },
    "claude-opus-4-20250514" => %{
      replacement: "claude-opus-4-8",
      deprecated_at: "2026-04-14",
      retirement_date: "2026-06-15"
    },
    "claude-sonnet-4" => %{
      replacement: "claude-sonnet-5-5",
      deprecated_at: "2026-04-14",
      retirement_date: "2026-06-15"
    },
    "claude-sonnet-4-0" => %{
      replacement: "claude-sonnet-5-5",
      deprecated_at: "2026-04-14",
      retirement_date: "2026-06-15"
    },
    "claude-sonnet-4-20250514" => %{
      replacement: "claude-sonnet-5-5",
      deprecated_at: "2026-04-14",
      retirement_date: "2026-06-15"
    },
    "claude-opus-4-1-20250805" => %{
      replacement: "claude-opus-4-8",
      retirement_date: "2026-08-05"
    },
    "claude-3-7-sonnet-20250219" => %{
      replacement: "claude-sonnet-5-5",
      retirement_date: "2026-02-19"
    },
    "claude-3-5-sonnet-20240620" => %{
      replacement: "claude-sonnet-5-5",
      retirement_date: "2025-10-28"
    },
    "claude-3-5-sonnet-20241022" => %{
      replacement: "claude-sonnet-5-5",
      retirement_date: "2025-10-28"
    },
    "claude-3-sonnet-20240229" => %{
      replacement: "claude-sonnet-5-5",
      retirement_date: "2025-07-21"
    },
    "claude-3-opus-20240229" => %{
      replacement: "claude-opus-4-8",
      retirement_date: "2026-01-05"
    },
    "claude-3-5-haiku-20241022" => %{
      replacement: "claude-haiku-4-5-20251001",
      retirement_date: "2026-02-19"
    },
    "claude-3-haiku-20240307" => %{
      replacement: "claude-haiku-4-5-20251001",
      retirement_date: "2026-04-20"
    },
    "claude-2.0" => %{replacement: "claude-opus-4-8", retirement_date: "2025-07-21"},
    "claude-2.1" => %{replacement: "claude-opus-4-8", retirement_date: "2025-07-21"},
    "claude-1.0" => %{
      replacement: "claude-haiku-4-5-20251001",
      retirement_date: "2024-11-06"
    },
    "claude-1.1" => %{
      replacement: "claude-haiku-4-5-20251001",
      retirement_date: "2024-11-06"
    },
    "claude-1.2" => %{
      replacement: "claude-haiku-4-5-20251001",
      retirement_date: "2024-11-06"
    },
    "claude-1.3" => %{
      replacement: "claude-haiku-4-5-20251001",
      retirement_date: "2024-11-06"
    },
    "claude-instant-1.0" => %{
      replacement: "claude-haiku-4-5-20251001",
      retirement_date: "2024-11-06"
    },
    "claude-instant-1.1" => %{
      replacement: "claude-haiku-4-5-20251001",
      retirement_date: "2024-11-06"
    },
    "claude-instant-1.2" => %{
      replacement: "claude-haiku-4-5-20251001",
      retirement_date: "2024-11-06"
    }
  }

  @claude_profile %{
    provider: :anthropic,
    text_inputs: true,
    image_inputs: true,
    image_url_inputs: true,
    pdf_inputs: true,
    text_outputs: true,
    reasoning_output: true,
    tool_calling: true,
    tool_choice: true,
    parallel_tool_calls: true,
    structured_output: true,
    streaming: true,
    usage_metadata: true,
    image_tool_message: true,
    pdf_tool_message: true,
    attachment: true,
    supported_params: Params.anthropic()
  }

  @claude_1m_profile Map.merge(@claude_profile, %{
                       status: :active,
                       max_input_tokens: 1_000_000,
                       max_output_tokens: 128_000,
                       reasoning_effort_levels: [:low, :medium, :high, :xhigh, :max],
                       reasoning_effort_default: :high
                     })

  @claude_200k_profile Map.merge(@claude_profile, %{max_input_tokens: 200_000, max_output_tokens: 64_000})

  @claude_5_1_profile Map.merge(@claude_1m_profile, %{
                        release_date: "2026-09-01",
                        last_updated: "2026-09-01",
                        structured_output_with_tools: true,
                        extra: %{
                          batch_input_price_per_mtok: 5.00,
                          batch_cached_input_price_per_mtok: 0.125,
                          batch_output_price_per_mtok: 25.00,
                          cache_read_price_per_mtok: 0.25,
                          cached_input_price_per_mtok: 0.25,
                          cache_write_5m_price_per_mtok: 12.50,
                          cache_write_1h_price_per_mtok: 20.00,
                          content_provenance: true,
                          inference_geo_us_multiplier: 1.1,
                          input_price_per_mtok: 10.00,
                          knowledge_cutoff: "2026-06",
                          mid_conversation_system_messages: true,
                          mid_conversation_tool_changes: true,
                          output_price_per_mtok: 50.00,
                          prefilled_model_turns: false,
                          prompt_cache_min_tokens: 512,
                          retirement_not_before: "2027-09-01",
                          sampling_controls: :default_only,
                          thinking_always_on: true,
                          thinking_mode: :adaptive_only,
                          training_data_cutoff: "2026-06",
                          tool_choice_modes: [:auto, :none]
                        }
                      })

  # The request and the output it asks for share one 1M-token window.
  @claude_5_5_profile Map.merge(@claude_5_1_profile, %{
                        context_limit_kind: :shared_input_output,
                        max_context_tokens: 1_000_000,
                        last_updated: "2026-10-08",
                        temperature: false,
                        extra: %{
                          availability: :general_availability,
                          batch_max_output_tokens: 300_000,
                          batch_output_beta: "output-300k-2026-03-24",
                          cost_currency: "USD",
                          inference_geo_us_multiplier: 1.1,
                          knowledge_cutoff: "2026-06",
                          mid_conversation_system_messages: true,
                          mid_conversation_tool_changes: true,
                          prefilled_model_turns: false,
                          pricing_last_checked: "2026-10-08",
                          prompt_cache_min_tokens: 512,
                          sampling_controls: :default_only,
                          thinking_default: :adaptive,
                          thinking_display_default: :omitted,
                          thinking_mode: :adaptive_only,
                          thinking_account_binding: true,
                          thinking_prefix_binding: true,
                          training_data_cutoff: "2026-06",
                          unsupported_server_tools: [:legacy_computer]
                        }
                      })

  @claude_5_2_profile Map.merge(@claude_5_5_profile, %{
                        release_date: "2026-11-09",
                        last_updated: "2026-11-09",
                        extra:
                          Map.merge(@claude_5_5_profile.extra, %{
                            batch_input_price_per_mtok: 4.00,
                            batch_cached_input_price_per_mtok: 0.10,
                            batch_output_price_per_mtok: 20.00,
                            cache_read_price_per_mtok: 0.20,
                            cached_input_price_per_mtok: 0.20,
                            cache_write_5m_price_per_mtok: 10.00,
                            cache_write_1h_price_per_mtok: 16.00,
                            compaction_on_demand: true,
                            fast_mode_price_multiplier: 2.0,
                            input_price_per_mtok: 8.00,
                            output_price_per_mtok: 40.00,
                            pricing_last_checked: "2026-11-12",
                            retirement_not_before: "2027-11-09",
                            supported_advisor_models: ["claude-fable-5-2", "claude-mythos-5-2"],
                            thinking_always_on: true,
                            thinking_types: [:adaptive],
                            tool_choice_modes: [:auto, :none]
                          })
                      })

  @claude_5_6_profile Map.merge(@claude_5_5_profile, %{
                        reasoning_effort_default: :medium,
                        release_date: "2026-12-21",
                        last_updated: "2026-12-23",
                        extra:
                          Map.merge(@claude_5_5_profile.extra, %{
                            knowledge_cutoff: "2026-10",
                            retirement_not_before: "2027-12-21",
                            server_side_fallbacks: :beta,
                            thinking_always_on: true,
                            thinking_types: [:adaptive],
                            tool_choice_modes: [:auto, :none],
                            training_data_cutoff: "2026-10"
                          })
                      })
  @opus_5_6_advisors ~w(claude-mythos-5-2 claude-fable-5-2 claude-mythos-5-1 claude-fable-5-1 claude-mythos-5
                        claude-fable-5 claude-opus-5-6 claude-opus-5-5 claude-opus-5)

  @profiles %{
    {:anthropic, "claude-opus-5-6"} =>
      Profile.new(
        Map.merge(@claude_5_6_profile, %{
          id: "claude-opus-5-6",
          name: "Claude Opus 5.6",
          extra:
            Map.merge(@claude_5_6_profile.extra, %{
              batch_input_price_per_mtok: 2.00,
              batch_cached_input_price_per_mtok: 0.10,
              batch_output_price_per_mtok: 10.00,
              cache_read_price_per_mtok: 0.20,
              cache_write_5m_price_per_mtok: 5.00,
              cache_write_1h_price_per_mtok: 8.00,
              input_price_per_mtok: 4.00,
              output_price_per_mtok: 20.00,
              supported_advisor_models: @opus_5_6_advisors
            })
        })
      ),
    {:anthropic, "claude-sonnet-5-6"} =>
      Profile.new(
        Map.merge(@claude_5_6_profile, %{
          id: "claude-sonnet-5-6",
          name: "Claude Sonnet 5.6",
          extra:
            Map.merge(@claude_5_6_profile.extra, %{
              batch_input_price_per_mtok: 1.00,
              batch_cached_input_price_per_mtok: 0.05,
              batch_output_price_per_mtok: 5.00,
              cache_read_price_per_mtok: 0.10,
              cache_write_5m_price_per_mtok: 2.50,
              cache_write_1h_price_per_mtok: 4.00,
              input_price_per_mtok: 2.00,
              output_price_per_mtok: 10.00,
              supported_advisor_models: ["claude-sonnet-5-6" | @opus_5_6_advisors]
            })
        })
      ),
    {:anthropic, "claude-fable-5-2"} =>
      Profile.new(Map.merge(@claude_5_2_profile, %{id: "claude-fable-5-2", name: "Claude Fable 5.2"})),
    {:anthropic, "claude-mythos-5-2"} =>
      Profile.new(
        Map.merge(@claude_5_2_profile, %{
          id: "claude-mythos-5-2",
          name: "Claude Mythos 5.2",
          extra: Map.put(@claude_5_2_profile.extra, :availability, :verified_access)
        })
      ),
    {:anthropic, "claude-haiku-5-5"} =>
      Profile.new(
        Map.merge(@claude_5_5_profile, %{
          id: "claude-haiku-5-5",
          name: "Claude Haiku 5.5",
          reasoning_effort_default: :medium,
          release_date: "2026-10-07",
          extra:
            Map.merge(@claude_5_5_profile.extra, %{
              batch_input_price_per_mtok: 0.05,
              batch_cached_input_price_per_mtok: 0.005,
              batch_output_price_per_mtok: 0.25,
              cache_read_price_per_mtok: 0.01,
              cached_input_price_per_mtok: 0.01,
              cache_write_5m_price_per_mtok: 0.125,
              cache_write_1h_price_per_mtok: 0.20,
              input_price_per_mtok: 0.10,
              long_context_pricing: %{
                threshold_tokens: 100_000,
                input_price_per_mtok: 0.50,
                output_price_per_mtok: 2.50,
                cache_read_price_per_mtok: 0.05,
                cached_input_price_per_mtok: 0.05,
                cache_write_5m_price_per_mtok: 0.625,
                cache_write_1h_price_per_mtok: 1.00,
                batch_input_price_per_mtok: 0.25,
                batch_cached_input_price_per_mtok: 0.025,
                batch_output_price_per_mtok: 1.25
              },
              output_price_per_mtok: 0.50,
              pricing_source_url: "https://platform.claude.com/docs/en/models/haiku-5-5/overview",
              priority_tier: false,
              retirement_not_before: "2027-10-07",
              server_side_fallbacks: false,
              thinking_disabled_max_effort: :high,
              thinking_types: [:adaptive, :disabled],
              tool_choice_modes: [:auto, :none, :any, :tool]
            })
        })
      ),
    {:anthropic, "claude-sonnet-5-5"} =>
      Profile.new(
        Map.merge(@claude_5_5_profile, %{
          id: "claude-sonnet-5-5",
          name: "Claude Sonnet 5.5",
          release_date: "2026-09-28",
          extra:
            Map.merge(@claude_5_5_profile.extra, %{
              batch_input_price_per_mtok: 1.00,
              batch_cached_input_price_per_mtok: 0.05,
              batch_output_price_per_mtok: 5.00,
              cache_read_price_per_mtok: 0.10,
              cached_input_price_per_mtok: 0.10,
              cache_write_5m_price_per_mtok: 2.50,
              cache_write_1h_price_per_mtok: 4.00,
              compaction_on_demand: true,
              input_price_per_mtok: 2.00,
              output_price_per_mtok: 10.00,
              pricing_source_url: "https://platform.claude.com/docs/en/models/sonnet-5-5/overview",
              pricing_history: [
                %{effective_at: nil, cached_input_price_per_mtok: 0.20},
                %{effective_at: "2026-10-07T00:00:00Z", cached_input_price_per_mtok: 0.10}
              ],
              retirement_not_before: "2027-09-28",
              server_side_fallbacks: :beta,
              unsupported_advisor_models: ["claude-opus-4-8", "claude-opus-4-7", "claude-sonnet-5"],
              thinking_between_tools_max_effort: :high,
              thinking_types: [:adaptive, :between_tools],
              tool_choice_modes: [:auto, :none]
            })
        })
      ),
    {:anthropic, "claude-opus-5-5"} =>
      Profile.new(
        Map.merge(@claude_5_1_profile, %{
          id: "claude-opus-5-5",
          name: "Claude Opus 5.5",
          reasoning_effort_default: :medium,
          release_date: "2026-09-22",
          last_updated: "2026-09-23",
          extra:
            Map.merge(@claude_5_1_profile.extra, %{
              availability: :general_availability,
              batch_input_price_per_mtok: 2.00,
              batch_cached_input_price_per_mtok: 0.10,
              batch_output_price_per_mtok: 10.00,
              cache_read_price_per_mtok: 0.20,
              cached_input_price_per_mtok: 0.20,
              cache_write_5m_price_per_mtok: 5.00,
              cache_write_1h_price_per_mtok: 8.00,
              compaction_on_demand: true,
              fast_mode_price_multiplier: 2.0,
              input_price_per_mtok: 4.00,
              output_price_per_mtok: 20.00,
              pricing_source_url: "https://platform.claude.com/docs/en/models/opus-5-5/overview",
              pricing_last_checked: "2026-09-23",
              retirement_not_before: "2027-09-22",
              unsupported_server_tools: [:legacy_computer]
            })
        })
      ),
    {:anthropic, "claude-fable-5-1"} =>
      Profile.new(
        Map.merge(@claude_5_1_profile, %{
          id: "claude-fable-5-1",
          name: "Claude Fable 5.1",
          extra: Map.put(@claude_5_1_profile.extra, :availability, :general_availability)
        })
      ),
    {:anthropic, "claude-mythos-5-1"} =>
      Profile.new(
        Map.merge(@claude_5_1_profile, %{
          id: "claude-mythos-5-1",
          name: "Claude Mythos 5.1",
          extra: Map.put(@claude_5_1_profile.extra, :availability, :verified_access)
        })
      ),
    {:anthropic, "claude-opus-5"} =>
      Profile.new(
        Map.merge(@claude_1m_profile, %{
          id: "claude-opus-5",
          name: "Claude Opus 5",
          release_date: "2026-07-24",
          last_updated: "2026-07-24",
          extra: %{
            batch_input_price_per_mtok: 2.50,
            batch_output_price_per_mtok: 12.50,
            cache_read_price_per_mtok: 0.50,
            cache_write_5m_price_per_mtok: 6.25,
            cache_write_1h_price_per_mtok: 10.00,
            fast_mode: :research_preview,
            fast_mode_beta: "fast-mode-2026-02-01",
            fast_mode_price_multiplier: 2,
            inference_geo_us_multiplier: 1.1,
            input_price_per_mtok: 5.00,
            mid_conversation_system_messages: true,
            mid_conversation_tool_changes: :beta,
            output_price_per_mtok: 25.00,
            prefilled_model_turns: false,
            priority_tier: false,
            prompt_cache_min_tokens: 512,
            retirement_not_before: "2027-07-24",
            sampling_controls: :default_only,
            server_side_fallbacks: :beta,
            thinking_default: :adaptive,
            thinking_disabled_max_effort: :high,
            thinking_mode: :adaptive_only
          }
        })
      ),
    {:anthropic, "claude-sonnet-5"} =>
      Profile.new(
        Map.merge(@claude_1m_profile, %{
          id: "claude-sonnet-5",
          name: "Claude Sonnet 5",
          release_date: "2026-06-30",
          last_updated: "2026-06-30",
          extra: %{
            cache_read_price_per_mtok: 0.20,
            cache_write_5m_price_per_mtok: 2.50,
            cache_write_1h_price_per_mtok: 4.00,
            input_price_per_mtok: 2.00,
            output_price_per_mtok: 10.00,
            batch_input_price_per_mtok: 1.00,
            batch_output_price_per_mtok: 5.00,
            inference_geo_us_multiplier: 1.1,
            prefilled_model_turns: false,
            prompt_cache_min_tokens: 1024,
            retirement_not_before: "2027-06-30",
            sampling_controls: :default_only,
            thinking_mode: :adaptive_only
          }
        })
      ),
    {:anthropic, "claude-fable-5"} =>
      Profile.new(
        Map.merge(@claude_1m_profile, %{
          id: "claude-fable-5",
          name: "Claude Fable 5",
          release_date: "2026-06-09",
          last_updated: "2026-06-09",
          extra: %{
            mid_conversation_system_messages: true,
            cache_read_price_per_mtok: 1.00,
            cache_write_5m_price_per_mtok: 12.50,
            cache_write_1h_price_per_mtok: 20.00,
            input_price_per_mtok: 10.00,
            output_price_per_mtok: 50.00,
            batch_input_price_per_mtok: 5.00,
            batch_output_price_per_mtok: 25.00,
            inference_geo_us_multiplier: 1.1,
            prefilled_model_turns: false,
            prompt_cache_min_tokens: 512,
            retirement_not_before: "2027-06-09",
            sampling_controls: :default_only,
            thinking_always_on: true,
            thinking_mode: :adaptive_only
          }
        })
      ),
    {:anthropic, "claude-mythos-5"} =>
      Profile.new(
        Map.merge(@claude_1m_profile, %{
          id: "claude-mythos-5",
          name: "Claude Mythos 5",
          release_date: "2026-06-09",
          last_updated: "2026-06-09",
          extra: %{
            availability: :verified_access,
            server_side_fallbacks: false,
            mid_conversation_system_messages: true,
            cache_read_price_per_mtok: 1.00,
            cache_write_5m_price_per_mtok: 12.50,
            cache_write_1h_price_per_mtok: 20.00,
            input_price_per_mtok: 10.00,
            output_price_per_mtok: 50.00,
            batch_input_price_per_mtok: 5.00,
            batch_output_price_per_mtok: 25.00,
            inference_geo_us_multiplier: 1.1,
            prefilled_model_turns: false,
            prompt_cache_min_tokens: 512,
            retirement_not_before: "2027-06-09",
            sampling_controls: :default_only,
            thinking_always_on: true,
            thinking_mode: :adaptive_only
          }
        })
      ),
    {:anthropic, "claude-opus-4-8"} =>
      Profile.new(
        Map.merge(@claude_1m_profile, %{
          id: "claude-opus-4-8",
          name: "Claude Opus 4.8",
          release_date: "2026-05-28",
          last_updated: "2026-05-28",
          extra: %{
            mid_conversation_system_messages: true,
            cache_read_price_per_mtok: 0.50,
            cache_write_5m_price_per_mtok: 6.25,
            cache_write_1h_price_per_mtok: 10.00,
            input_price_per_mtok: 5.00,
            output_price_per_mtok: 25.00,
            batch_input_price_per_mtok: 2.50,
            batch_output_price_per_mtok: 12.50,
            inference_geo_us_multiplier: 1.1,
            prefilled_model_turns: false,
            prompt_cache_min_tokens: 1024,
            retirement_not_before: "2027-05-28",
            sampling_controls: :default_only,
            thinking_mode: :adaptive_only
          }
        })
      ),
    {:anthropic, "claude-opus-4-7"} =>
      Profile.new(
        Map.merge(@claude_1m_profile, %{
          id: "claude-opus-4-7",
          name: "Claude Opus 4.7",
          release_date: "2026-04-16",
          last_updated: "2026-04-16",
          extra: %{
            cache_read_price_per_mtok: 0.50,
            cache_write_5m_price_per_mtok: 6.25,
            cache_write_1h_price_per_mtok: 10.00,
            input_price_per_mtok: 5.00,
            output_price_per_mtok: 25.00,
            batch_input_price_per_mtok: 2.50,
            batch_output_price_per_mtok: 12.50,
            inference_geo_us_multiplier: 1.1,
            prefilled_model_turns: false,
            prompt_cache_min_tokens: 2048,
            retirement_not_before: "2027-04-16",
            sampling_controls: :default_only,
            thinking_mode: :adaptive_only
          }
        })
      ),
    {:anthropic, "claude-opus-4-6"} =>
      Profile.new(
        Map.merge(@claude_1m_profile, %{
          id: "claude-opus-4-6",
          name: "Claude Opus 4.6",
          release_date: "2026-02-05",
          last_updated: "2026-02-05",
          reasoning_effort_levels: [:low, :medium, :high, :max],
          extra: %{
            cache_read_price_per_mtok: 0.50,
            cache_write_5m_price_per_mtok: 6.25,
            cache_write_1h_price_per_mtok: 10.00,
            input_price_per_mtok: 5.00,
            output_price_per_mtok: 25.00,
            batch_input_price_per_mtok: 2.50,
            batch_output_price_per_mtok: 12.50,
            inference_geo_us_multiplier: 1.1,
            prefilled_model_turns: false,
            prompt_cache_min_tokens: 4096,
            retirement_not_before: "2027-02-05"
          }
        })
      ),
    {:anthropic, "claude-sonnet-4-6"} =>
      Profile.new(
        Map.merge(@claude_1m_profile, %{
          id: "claude-sonnet-4-6",
          name: "Claude Sonnet 4.6",
          release_date: "2026-02-17",
          last_updated: "2026-02-17",
          reasoning_effort_levels: [:low, :medium, :high, :max],
          extra: %{
            cache_read_price_per_mtok: 0.30,
            cache_write_5m_price_per_mtok: 3.75,
            cache_write_1h_price_per_mtok: 6.00,
            input_price_per_mtok: 3.00,
            output_price_per_mtok: 15.00,
            batch_input_price_per_mtok: 1.50,
            batch_output_price_per_mtok: 7.50,
            inference_geo_us_multiplier: 1.1,
            prefilled_model_turns: false,
            prompt_cache_min_tokens: 1024,
            retirement_not_before: "2027-02-17"
          }
        })
      ),
    {:anthropic, "claude-haiku-4-5-20251001"} =>
      Profile.new(
        Map.merge(@claude_200k_profile, %{
          id: "claude-haiku-4-5-20251001",
          name: "Claude Haiku 4.5",
          release_date: "2025-10-15",
          last_updated: "2025-10-15",
          structured_output: false,
          supported_params: Params.anthropic() -- [:effort, :reasoning_effort],
          extra: %{
            cache_read_price_per_mtok: 0.10,
            cache_write_5m_price_per_mtok: 1.25,
            cache_write_1h_price_per_mtok: 2.00,
            input_price_per_mtok: 1.00,
            output_price_per_mtok: 5.00,
            batch_input_price_per_mtok: 0.50,
            batch_output_price_per_mtok: 2.50,
            prompt_cache_min_tokens: 4096,
            retirement_not_before: "2026-10-15"
          }
        })
      ),
    {:anthropic, "claude-haiku-4-5"} =>
      Profile.new(
        Map.merge(@claude_200k_profile, %{
          id: "claude-haiku-4-5",
          name: "Claude Haiku 4.5 (latest)",
          release_date: "2025-10-15",
          last_updated: "2025-10-15",
          supported_params: Params.anthropic() -- [:effort, :reasoning_effort],
          extra: %{
            cache_read_price_per_mtok: 0.10,
            cache_write_5m_price_per_mtok: 1.25,
            cache_write_1h_price_per_mtok: 2.00,
            input_price_per_mtok: 1.00,
            output_price_per_mtok: 5.00,
            batch_input_price_per_mtok: 0.50,
            batch_output_price_per_mtok: 2.50,
            prompt_cache_min_tokens: 4096,
            retirement_not_before: "2026-10-15"
          }
        })
      )
  }
  # Anthropic assigns CVP access to the workspace. These are native model IDs.
  @cvp_models ~w(claude-mythos-5-2 claude-mythos-5-1 claude-opus-5-6 claude-opus-5-5 claude-sonnet-5-6
                 claude-sonnet-5-5)
  # Per-feature model lists, as Anthropic's feature pages give them.
  @async_tool_models ~w(claude-fable-5-2 claude-mythos-5-2 claude-fable-5-1 claude-mythos-5-1 claude-fable-5
                        claude-mythos-5 claude-opus-5-6 claude-opus-5-5 claude-opus-5 claude-sonnet-5-6
                        claude-sonnet-5-5 claude-sonnet-5 claude-haiku-5-5 claude-opus-4-8)
  @batch_300k_models ~w(claude-opus-5-5 claude-opus-5 claude-sonnet-5-5 claude-sonnet-5 claude-haiku-5-5
                        claude-opus-4-8 claude-opus-4-7 claude-opus-4-6 claude-sonnet-4-6)
  @no_on_demand_compaction ~w(claude-haiku-4-5 claude-haiku-4-5-20251001)
  @preserved_thinking_models ~w(claude-fable-5-2 claude-mythos-5-2 claude-fable-5-1 claude-mythos-5-1
                                claude-opus-5-6 claude-opus-5-5 claude-sonnet-5-6 claude-sonnet-5-5 claude-haiku-5-5)
  @profiles Map.new(@profiles, fn {key, profile} ->
              extra =
                profile.extra
                |> Map.put(:pricing_last_checked, "2026-12-23")
                |> Map.put(:pricing_source_url, "https://platform.claude.com/docs/en/about-claude/pricing")
                |> Map.put(:async_tools, profile.id in @async_tool_models)
                |> Map.put(:compaction_on_demand, profile.id not in @no_on_demand_compaction)
                |> Map.put(:thinking_prefix_binding, profile.id in @preserved_thinking_models)
                |> Map.drop([:batch_max_output_tokens, :batch_output_beta])

              extra =
                if profile.id in @batch_300k_models,
                  do:
                    Map.merge(extra, %{batch_max_output_tokens: 300_000, batch_output_beta: "output-300k-2026-03-24"}),
                  else: extra

              extra =
                if price = extra[:cache_read_price_per_mtok],
                  do: Map.put_new(extra, :cached_input_price_per_mtok, price),
                  else: extra

              extra =
                if profile.id in @cvp_models, do: Map.put(extra, :access_program, :cyber_verification), else: extra

              {key, %{profile | extra: extra}}
            end)

  def profiles, do: Map.values(@profiles)

  def validate_model(model) do
    cond do
      metadata = @anthropic_deprecated_models[model] ->
        ProfileRegistry.deprecated_error(:anthropic, model, "Anthropic model is deprecated", metadata)

      metadata = @anthropic_retired_models[model] ->
        ProfileRegistry.deprecated_error(:anthropic, model, "Anthropic model is retired", metadata)

      true ->
        :ok
    end
  end

  def resolve(model) do
    with :ok <- validate_model(model), do: ProfileRegistry.fetch_or_fallback(@profiles, :anthropic, model)
  end
end
