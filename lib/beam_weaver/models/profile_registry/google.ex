defmodule BeamWeaver.Models.ProfileRegistry.Google do
  @moduledoc false

  alias BeamWeaver.Core.Error
  alias BeamWeaver.Models.Profile
  alias BeamWeaver.Models.ProfileRegistry
  alias BeamWeaver.Models.ProfileRegistry.Params

  # Verified against Google's model, pricing and deprecation pages on 2026-10-19.
  @deprecated_google_models %{
    "gemini-2.5-computer-use-preview-10-2025" => %{shutdown_date: "2026-07-28", replacement: "gemini-3.8-flash"},
    "gemini-3.1-flash-image-preview" => %{shutdown_date: "2026-06-25", replacement: "gemini-nano-banana-2.1"},
    "gemini-3-pro-image-preview" => %{shutdown_date: "2026-06-25", replacement: "gemini-3-pro-image"},
    "gemini-3.1-flash-lite-preview" => %{
      shutdown_date: "2026-05-25",
      replacement: "gemini-3.5-flash-lite"
    },
    "gemini-3-pro-preview" => %{
      shutdown_date: "2026-03-09",
      replacement: "gemini-3.1-pro-preview"
    },
    "gemini-2.5-pro-preview-03-25" => %{
      shutdown_date: "2025-12-02",
      replacement: "gemini-3.1-pro-preview"
    },
    "gemini-2.5-pro-preview-05-06" => %{
      shutdown_date: "2025-12-02",
      replacement: "gemini-3.1-pro-preview"
    },
    "gemini-2.5-pro-preview-06-05" => %{
      shutdown_date: "2025-12-02",
      replacement: "gemini-3.1-pro-preview"
    },
    "gemini-2.5-flash-lite-preview-09-2025" => %{
      shutdown_date: "2026-03-31",
      replacement: "gemini-3.5-flash-lite"
    },
    "gemini-2.5-flash-preview-05-20" => %{
      shutdown_date: "2025-11-18",
      replacement: "gemini-3.6-flash"
    },
    "gemini-2.5-flash-image-preview" => %{
      shutdown_date: "2026-01-15",
      replacement: "gemini-nano-banana-2.1"
    },
    "gemini-2.5-flash-preview-09-25" => %{
      shutdown_date: "2026-02-17",
      replacement: "gemini-3.6-flash"
    },
    "gemini-2.0-flash" => %{
      shutdown_date: "2026-06-01",
      replacement: "gemini-3.6-flash"
    },
    "gemini-2.0-flash-001" => %{
      shutdown_date: "2026-06-01",
      replacement: "gemini-3.6-flash"
    },
    "gemini-2.0-flash-lite" => %{
      shutdown_date: "2026-06-01",
      replacement: "gemini-3.5-flash-lite"
    },
    "gemini-2.0-flash-lite-001" => %{
      shutdown_date: "2026-06-01",
      replacement: "gemini-3.5-flash-lite"
    },
    "gemini-2.0-flash-preview-image-generation" => %{
      shutdown_date: "2025-11-14",
      replacement: "gemini-nano-banana-2.1"
    },
    "gemini-2.0-flash-lite-preview" => %{
      shutdown_date: "2025-12-09",
      replacement: "gemini-3.5-flash-lite"
    },
    "gemini-2.0-flash-lite-preview-02-05" => %{
      shutdown_date: "2025-12-09",
      replacement: "gemini-3.5-flash-lite"
    },
    "gemini-2.0-flash-live-001" => %{
      shutdown_date: "2025-12-09",
      replacement: "gemini-3.8-live"
    },
    "gemini-live-2.5-flash-preview" => %{
      shutdown_date: "2025-12-09",
      replacement: "gemini-3.8-live"
    }
  }

  @scheduled_google_models %{
    "gemini-2.5-flash-image" => %{
      scheduled_shutdown_date: "2027-03-15",
      recommended_replacement: "gemini-3.1-flash-lite-image"
    },
    "gemini-3.1-flash-tts-preview" => %{
      scheduled_shutdown_date: "2026-11-17",
      recommended_replacement: "gemini-3.8-flash-tts"
    },
    "gemini-3.1-flash-live-preview" => %{
      scheduled_shutdown_date: "2026-11-17",
      recommended_replacement: "gemini-3.8-live"
    },
    "gemini-2.5-flash-native-audio-preview-12-2025" => %{
      scheduled_shutdown_date: "2026-11-17",
      recommended_replacement: "gemini-3.8-live"
    },
    "gemini-2.5-flash-preview-tts" => %{
      scheduled_shutdown_date: "2026-11-17",
      recommended_replacement: "gemini-3.8-flash-tts"
    },
    "gemini-2.5-pro-preview-tts" => %{
      scheduled_shutdown_date: "2026-11-17",
      recommended_replacement: "gemini-3.8-flash-tts"
    }
  }

  @rerouted_google_models %{
    "gemini-2.5-pro" => "gemini-3.8-flash",
    "gemini-2.5-flash" => "gemini-3.5-flash-lite"
  }
  @scheduled_google_models Map.merge(@scheduled_google_models, %{
                             "gemini-4-argon" => %{
                               scheduled_shutdown_date: "2026-12-15",
                               recommended_replacement: "gemini-4-carbon"
                             },
                             "gemini-3.1-flash-lite" => %{
                               scheduled_shutdown_date: "2027-05-07",
                               recommended_replacement: "gemini-3.5-flash-lite"
                             }
                           })

  @unavailable_google_models %{
    "gemini-3.5-flash-cyber" => %{
      access: :codemender_limited_access,
      reason: "Gemini 3.5 Flash Cyber is limited to governments and trusted partners through CodeMender"
    }
  }

  @gemini_profile %{
    provider: :google,
    max_input_tokens: 1_048_576,
    max_output_tokens: 65_536,
    text_inputs: true,
    image_inputs: true,
    image_url_inputs: true,
    audio_inputs: true,
    video_inputs: true,
    pdf_inputs: true,
    text_outputs: true,
    reasoning_output: true,
    tool_calling: true,
    tool_choice: true,
    parallel_tool_calls: true,
    structured_output: true,
    structured_output_max_schema_bytes: 8_000,
    structured_output_max_schema_properties: 80,
    streaming: true,
    usage_metadata: true,
    image_tool_message: true,
    pdf_tool_message: true,
    attachment: true
  }

  @gemini_extra %{
    api_family: :gemini_developer,
    batch_api: true,
    caching: true,
    flex_inference: true,
    priority_inference: true,
    live_api: false,
    grounding_metadata: true,
    safety_settings: true,
    pricing_last_checked: "2026-10-19",
    pricing_source_url: "https://ai.google.dev/gemini-api/docs/pricing",
    lifecycle_source_url: "https://ai.google.dev/gemini-api/docs/deprecations",
    tool_pricing: %{
      google_search: %{price_per_1000_queries: 14.0, shared_free_queries_per_month: 5_000},
      google_maps: %{price_per_1000_queries: 14.0, shared_free_queries_per_month: 5_000}
    }
  }

  @gemini_flash_extra Map.merge(@gemini_extra, %{
                        input_price_per_mtok: 0.75,
                        cached_input_price_per_mtok: 0.075,
                        output_price_per_mtok: 3.75,
                        batch_input_price_per_mtok: 0.375,
                        batch_cached_input_price_per_mtok: 0.0375,
                        batch_output_price_per_mtok: 1.875,
                        flex_input_price_per_mtok: 0.375,
                        flex_cached_input_price_per_mtok: 0.0375,
                        flex_output_price_per_mtok: 1.875,
                        priority_input_price_per_mtok: 1.35,
                        priority_cached_input_price_per_mtok: 0.135,
                        priority_output_price_per_mtok: 6.75,
                        context_cache_storage_price_per_mtok_hour: 0.50,
                        pricing_source_url: "https://ai.google.dev/gemini-api/docs/pricing",
                        introductory_pricing_through: "2026-12-31",
                        regular_input_price_per_mtok: 1.50,
                        regular_cached_input_price_per_mtok: 0.15,
                        regular_output_price_per_mtok: 7.50,
                        pricing_history: [
                          %{
                            effective_at: nil,
                            input_price_per_mtok: 0.75,
                            cached_input_price_per_mtok: 0.075,
                            output_price_per_mtok: 3.75
                          },
                          %{
                            effective_at: "2027-01-01T00:00:00Z",
                            input_price_per_mtok: 1.50,
                            cached_input_price_per_mtok: 0.15,
                            output_price_per_mtok: 7.50
                          }
                        ],
                        default_thinking_level: :medium,
                        prefilled_model_turns: false,
                        built_in_tools: [
                          :code_execution,
                          :computer_use,
                          :file_search,
                          :google_maps,
                          :google_search,
                          :url_context
                        ],
                        computer_use: :general_availability
                      })

  @gemini_4_profile Map.merge(@gemini_profile, %{
                      status: :active,
                      context_limit_kind: :shared_input_output,
                      max_context_tokens: 1_048_576,
                      max_output_tokens: 1_048_576,
                      temperature: false,
                      supported_params: Params.google_gemini_4()
                    })

  @gemini_4_extra Map.merge(@gemini_extra, %{
                    implicit_caching: true,
                    explicit_caching: false,
                    implicit_cache_min_tokens: 4_096,
                    streaming_output_limit: 65_536,
                    long_decode_max_output_tokens: 1_048_576,
                    long_decode: :automatic_continuation,
                    default_max_output_tokens: 65_536,
                    recommended_timeout_ms: 1_200_000,
                    built_in_tools: [
                      :code_execution,
                      :computer_use,
                      :file_search,
                      :google_maps,
                      :google_search,
                      :url_context
                    ],
                    computer_use: :general_availability
                  })

  @gemini_4_intro_pricing %{
    introductory_pricing_through: "2026-11-30",
    regular_input_price_per_mtok: 4.00,
    regular_cached_input_price_per_mtok: 0.20,
    regular_output_price_per_mtok: 20.00,
    pricing_history: [
      %{effective_at: nil, input_price_per_mtok: 2.00, cached_input_price_per_mtok: 0.10, output_price_per_mtok: 10.00},
      %{
        effective_at: "2026-12-01T00:00:00Z",
        input_price_per_mtok: 4.00,
        cached_input_price_per_mtok: 0.20,
        output_price_per_mtok: 20.00
      }
    ]
  }

  @gemini_4_specs [
    {"gemini-4-carbon", "Gemini 4 Carbon", "2026-11-10", :medium, 32_768, false, {2.00, 0.10, 10.00},
     {3.60, 0.18, 18.00}},
    {"gemini-4-hydrogen", "Gemini 4 Hydrogen", "2026-11-12", :high, 65_536, true, {1.50, 0.075, 7.50},
     {2.70, 0.135, 13.50}},
    {"gemini-4-neon", "Gemini 4 Neon", "2026-11-18", :high, 65_536, false, {3.00, 0.15, 15.00}, {5.40, 0.27, 27.00}}
  ]

  @gemini_4_profiles Map.new(@gemini_4_specs, fn {id, name, released, thinking, sync_limit, free_tier,
                                                  {input, cached, output},
                                                  {priority_input, priority_cached, priority_output}} ->
                       levels = if thinking == :high, do: [:low, :medium, :high, :xhigh], else: [:low, :medium, :high]

                       promotion =
                         if id == "gemini-4-carbon", do: @gemini_4_intro_pricing, else: %{}

                       extra =
                         @gemini_4_extra
                         |> Map.merge(promotion)
                         |> Map.merge(%{
                           model_source_url: "https://aistudio.google.com/docs/models/#{id}",
                           pricing_source_url: "https://aistudio.google.com/docs/pricing##{id}",
                           pricing_last_checked: "2026-11-19",
                           free_tier: free_tier,
                           thinking_levels: levels,
                           default_thinking_level: thinking,
                           non_streaming_output_limit: sync_limit,
                           input_price_per_mtok: input,
                           cached_input_price_per_mtok: cached,
                           output_price_per_mtok: output,
                           batch_input_price_per_mtok: input / 2,
                           batch_cached_input_price_per_mtok: cached / 2,
                           batch_output_price_per_mtok: output / 2,
                           flex_input_price_per_mtok: input / 2,
                           flex_cached_input_price_per_mtok: cached / 2,
                           flex_output_price_per_mtok: output / 2,
                           priority_input_price_per_mtok: priority_input,
                           priority_cached_input_price_per_mtok: priority_cached,
                           priority_output_price_per_mtok: priority_output
                         })

                       {{:google, id},
                        Profile.new(
                          Map.merge(@gemini_4_profile, %{
                            id: id,
                            name: name,
                            release_date: released,
                            last_updated: released || "2026-10-19",
                            reasoning_effort_levels: levels,
                            reasoning_effort_default: thinking,
                            extra: extra
                          })
                        )}
                     end)

  @profiles %{
    {:google, "gemini-decision-1"} =>
      Profile.new(%{
        provider: :google,
        id: "gemini-decision-1",
        name: "Gemini Decision 1",
        status: :active,
        release_date: "2026-11-11",
        max_input_tokens: 262_144,
        max_output_tokens: 0,
        image_inputs: true,
        image_url_inputs: true,
        audio_inputs: true,
        video_inputs: true,
        pdf_inputs: true,
        text_outputs: false,
        decision_outputs: true,
        usage_metadata: true,
        extra: %{
          api_family: :decisions,
          input_price_per_mtok: 0.10,
          output_price_per_mtok: 0.0,
          cost_currency: "USD",
          pricing_source_url: "https://aistudio.google.com/docs/pricing#gemini-decision"
        }
      }),
    {:google, "gemini-3.8-flash"} =>
      Profile.new(
        Map.merge(@gemini_profile, %{
          id: "gemini-3.8-flash",
          name: "Gemini 3.8 Flash",
          status: :active,
          release_date: "2026-09-02",
          last_updated: "2026-09-02",
          supported_params: Params.google_latest_flash(),
          extra: Map.put(@gemini_flash_extra, :thinking_levels, [:low, :medium, :high])
        })
      ),
    {:google, "gemini-3.6-flash"} =>
      Profile.new(
        Map.merge(@gemini_profile, %{
          id: "gemini-3.6-flash",
          name: "Gemini 3.6 Flash",
          status: :active,
          release_date: "2026-07-21",
          last_updated: "2026-08-27",
          supported_params: Params.google_latest_flash(),
          extra: @gemini_flash_extra
        })
      ),
    {:google, "gemini-3.5-flash-lite"} =>
      Profile.new(
        Map.merge(@gemini_profile, %{
          id: "gemini-3.5-flash-lite",
          name: "Gemini 3.5 Flash-Lite",
          status: :active,
          release_date: "2026-07-21",
          last_updated: "2026-07-21",
          supported_params: Params.google_latest_flash(),
          extra:
            Map.merge(@gemini_extra, %{
              input_price_per_mtok: 0.30,
              cached_input_price_per_mtok: 0.03,
              output_price_per_mtok: 2.50,
              batch_input_price_per_mtok: 0.15,
              batch_cached_input_price_per_mtok: 0.02,
              batch_output_price_per_mtok: 1.25,
              flex_input_price_per_mtok: 0.15,
              flex_cached_input_price_per_mtok: 0.02,
              flex_output_price_per_mtok: 1.25,
              priority_input_price_per_mtok: 0.54,
              priority_cached_input_price_per_mtok: 0.05,
              priority_output_price_per_mtok: 4.50,
              context_cache_storage_price_per_mtok_hour: 1.00,
              default_thinking_level: :minimal,
              prefilled_model_turns: false,
              built_in_tools: [:code_execution, :computer_use, :file_search, :google_maps, :google_search, :url_context],
              computer_use: :general_availability
            })
        })
      ),
    {:google, "gemini-3.1-pro-preview"} =>
      Profile.new(
        Map.merge(@gemini_profile, %{
          id: "gemini-3.1-pro-preview",
          name: "Gemini 3.1 Pro Preview",
          release_date: "2026-02-19",
          last_updated: "2026-08-27",
          supported_params: Params.google(),
          extra:
            Map.merge(@gemini_extra, %{
              knowledge_cutoff: "2025-01",
              input_price_per_mtok: 2.00,
              cached_input_price_per_mtok: 0.20,
              output_price_per_mtok: 12.00,
              higher_context_pricing_threshold_tokens: 200_000,
              higher_context_input_price_per_mtok: 4.00,
              higher_context_cached_input_price_per_mtok: 0.40,
              higher_context_output_price_per_mtok: 18.00,
              batch_input_price_per_mtok: 1.00,
              batch_output_price_per_mtok: 6.00,
              higher_context_batch_input_price_per_mtok: 2.00,
              higher_context_batch_output_price_per_mtok: 9.00,
              flex_input_price_per_mtok: 1.00,
              flex_output_price_per_mtok: 6.00,
              higher_context_flex_input_price_per_mtok: 2.00,
              higher_context_flex_output_price_per_mtok: 9.00,
              priority_input_price_per_mtok: 3.60,
              priority_cached_input_price_per_mtok: 0.36,
              priority_output_price_per_mtok: 21.60,
              higher_context_priority_input_price_per_mtok: 7.20,
              higher_context_priority_cached_input_price_per_mtok: 0.72,
              higher_context_priority_output_price_per_mtok: 32.40,
              context_cache_storage_price_per_mtok_hour: 4.50,
              priority_context_cache_storage_price_per_mtok_hour: 8.10,
              pricing_source_url: "https://ai.google.dev/gemini-api/docs/pricing",
              built_in_tools: [:code_execution, :file_search, :google_maps, :google_search, :url_context],
              file_search_scope: :ai_studio_only,
              unsupported_tools: [:computer_use]
            })
        })
      )
  }
  @profiles Map.merge(@profiles, @gemini_4_profiles)
  @profiles Enum.reduce(
              [{"gemini-3.5-flash", "gemini-3.6-flash"}, {"gemini-3.7-flash", "gemini-3.8-flash"}],
              @profiles,
              fn {alias_id, canonical_id}, profiles ->
                {:ok, profile} = ProfileRegistry.fetch_alias(profiles, :google, alias_id, canonical_id)
                Map.put(profiles, {:google, alias_id}, %{profile | last_updated: "2026-10-19"})
              end
            )
  @deprecated_models @deprecated_google_models
                     |> Map.merge(
                       Map.new(@scheduled_google_models, fn {id, info} ->
                         {id, %{replacement: info.recommended_replacement, shutdown_date: info.scheduled_shutdown_date}}
                       end)
                     )
                     |> Map.merge(
                       Map.new(@rerouted_google_models, fn {id, replacement} ->
                         {id, %{replacement: replacement, reroutes_on: "2026-12-01"}}
                       end)
                     )

  def profiles, do: Map.values(@profiles)

  def validate_model(model) when is_map_key(@deprecated_models, model),
    do:
      ProfileRegistry.deprecated_error(
        :google,
        model,
        "Google model is deprecated or scheduled for shutdown",
        @deprecated_models[model]
      )

  def validate_model(_model), do: :ok

  def resolve(model, _today \\ nil) do
    with :ok <- validate_model(model) do
      case @unavailable_google_models[model] do
        nil ->
          ProfileRegistry.fetch_or_fallback(@profiles, :google, model)

        metadata ->
          {:error,
           Error.new(
             :unsupported_model,
             "Google model is not available through the Gemini API",
             Map.merge(metadata, %{provider: :google, model: model})
           )}
      end
    end
  end
end
