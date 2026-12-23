defmodule BeamWeaver.Models.ProfileRegistry.OpenAI do
  @moduledoc false

  alias BeamWeaver.Core.Error
  alias BeamWeaver.Models.Profile
  alias BeamWeaver.Models.ProfileRegistry
  alias BeamWeaver.Models.ProfileRegistry.Params

  @pricing_source_url "https://developers.openai.com/api/docs/pricing"
  @astra_source_url "https://developers.openai.com/api/docs/models/gpt-6-astra"

  @astra_responses_params Params.responses() --
                            [
                              :prompt_cache_retention,
                              :temperature,
                              :top_logprobs,
                              :top_p
                            ]

  @astra_chat_completions_params Params.chat_completions() --
                                   [
                                     :audio,
                                     :function_call,
                                     :functions,
                                     :logprobs,
                                     :modalities,
                                     :parallel_tool_calls,
                                     :prompt_cache_retention,
                                     :temperature,
                                     :tool_choice,
                                     :tools,
                                     :top_logprobs,
                                     :top_p,
                                     :web_search_options
                                   ]

  @openai_profile %{
    provider: :openai,
    status: :active,
    responses_api: true,
    chat_completions_api: true,
    tool_calling: true,
    tool_call_streaming: true,
    tool_choice: true,
    parallel_tool_calls: true,
    structured_output: true,
    structured_output_with_tools: true,
    streaming: true,
    usage_metadata: true,
    max_output_tokens: 128_000,
    image_inputs: true,
    image_url_inputs: true,
    image_tool_message: true,
    pdf_inputs: true,
    audio_inputs: false,
    reasoning_output: true,
    tokenizer: :o200k_base
  }

  @openai_astra_profile Profile.new(
                          Map.merge(@openai_profile, %{
                            id: "gpt-6-astra",
                            name: "GPT-6 Astra",
                            release_date: "2026-09-04",
                            last_updated: "2026-09-04",
                            supported_params: @astra_responses_params,
                            supported_params_by_api: %{
                              responses: @astra_responses_params,
                              chat_completions: @astra_chat_completions_params
                            },
                            max_input_tokens: 922_000,
                            max_context_tokens: 1_050_000,
                            video_inputs: false,
                            temperature: false,
                            reasoning_effort_levels: [:low, :medium, :high, :xhigh, :max],
                            extra: %{
                              frontier: true,
                              availability: :trusted_access_rollout,
                              knowledge_cutoff: "2026-04-30",
                              input_price_per_mtok: 10.00,
                              cached_input_price_per_mtok: 1.00,
                              cache_write_30m_price_per_mtok: 12.50,
                              cache_write_12h_price_per_mtok: 25.00,
                              output_price_per_mtok: 50.00,
                              cost_currency: "USD",
                              pricing_source_url: @astra_source_url,
                              higher_context_pricing_threshold_tokens: 272_000,
                              higher_context_input_multiplier: 2.0,
                              higher_context_output_multiplier: 1.5,
                              pricing_modes: [:standard, :batch, :flex, :fast, :priority],
                              batch_price_multiplier: 0.5,
                              flex_price_multiplier: 0.5,
                              fast_mode_price_multiplier: 2.0,
                              fast_mode_service_tiers: [:fast, :priority],
                              fast_mode_eu_data_residency: false,
                              unsupported_reasoning_efforts: [:none, :minimal],
                              reasoning_modes: [:standard, :pro],
                              persisted_reasoning_contexts: [:auto, :current_turn, :all_turns],
                              prompt_cache_modes: [:implicit, :explicit],
                              prompt_cache_ttl: "30m",
                              prompt_cache_write_multiplier: 1.25,
                              prompt_cache_read_discount_rate: 0.90,
                              chat_completions_tool_calling: false,
                              provider_capabilities: [
                                :async_tool_calling,
                                :computer_use,
                                :configuration_updates,
                                :explicit_prompt_caching,
                                :mid_turn_steering,
                                :persisted_reasoning,
                                :pro_reasoning_mode,
                                :programmatic_tool_calling
                              ]
                            }
                          })
                        )

  @gpt_6_capabilities [
    :async_tool_calling,
    :computer_use,
    :configuration_updates,
    :explicit_prompt_caching,
    :mid_turn_steering,
    :persisted_reasoning,
    :pro_reasoning_mode,
    :programmatic_tool_calling
  ]

  @gpt_62_defaults %{
    release_date: "2026-11-17",
    last_updated: "2026-11-17",
    pricing_last_checked: "2026-11-19",
    max_input_tokens: 922_000,
    max_context_tokens: 1_050_000,
    reasoning_required: true,
    background_windows: true,
    fast_mode_eu_data_residency: true,
    cache_read_discount_rate: 0.95,
    chat_completions_unsupported: [:prediction],
    provider_capabilities: [:multi_agent_beta | @gpt_6_capabilities],
    extra: %{
      flex_price_multiplier: nil,
      pricing_modes: [:standard, :batch, :fast, :priority, :ultrafast],
      ultrafast_price_multiplier: 6.0,
      ultrafast_promotional_price_multiplier: 3.0,
      ultrafast_promotional_pricing_ends_at: "2027-03-01T00:00:00-08:00"
    }
  }

  # GPT-6.3 Astra keeps the GPT-6.2 request rules, without Pro mode, Flex or
  # Ultrafast, and takes audio and video in Responses.
  @gpt_63_astra_spec Map.merge(@gpt_62_defaults, %{
                       id: "gpt-6.3-astra",
                       name: "GPT-6.3 Astra",
                       input: 8.00,
                       cached: 0.40,
                       output: 40.00,
                       cutoff: "2026-05-18",
                       release_date: "2026-12-11",
                       last_updated: "2026-12-11",
                       pricing_last_checked: "2026-12-19",
                       audio_inputs: true,
                       chat_completions_unsupported: [:prediction, :stop],
                       provider_capabilities:
                         [:audio_understanding, :multi_agent_beta, :persistent_reasoning, :video_understanding] ++
                           (@gpt_6_capabilities -- [:pro_reasoning_mode]),
                       extra: %{
                         flex_price_multiplier: nil,
                         pricing_modes: [:standard, :batch, :fast, :priority],
                         reasoning_modes: [:standard],
                         audio_input_apis: [:responses],
                         audio_billing: :input_tokens,
                         persistent_reasoning_deadlines: ["24h"],
                         model_source_url: "https://developers.openai.com/api/docs/models/gpt-6.3-astra"
                       }
                     })

  @gpt_6_specs [
    @gpt_63_astra_spec,
    Map.merge(@gpt_62_defaults, %{
      id: "gpt-6.2-astra",
      name: "GPT-6.2 Astra",
      input: 8.00,
      cached: 0.40,
      output: 40.00,
      cutoff: "2026-05-18"
    }),
    Map.merge(@gpt_62_defaults, %{
      id: "gpt-6.2-sol",
      name: "GPT-6.2 Sol",
      input: 2.00,
      cached: 0.10,
      output: 10.00,
      cutoff: "2026-06-01"
    }),
    %{
      id: "gpt-6.1-terra",
      name: "GPT-6.1 Terra",
      input: 1.00,
      cached: 0.05,
      output: 5.00,
      cutoff: "2026-06-01",
      release_date: "2026-10-26",
      last_updated: "2026-10-26",
      pricing_last_checked: "2026-11-12",
      max_input_tokens: 922_000,
      max_context_tokens: 1_050_000,
      responses_tools_only: true,
      background_windows: true,
      fast_mode_eu_data_residency: true,
      cache_read_discount_rate: 0.95,
      chat_completions_unsupported: [:prediction],
      provider_capabilities: [:computer_use, :explicit_prompt_caching]
    },
    %{
      id: "gpt-6.1-sol",
      name: "GPT-6.1 Sol",
      input: 2.00,
      cached: 0.10,
      output: 10.00,
      cutoff: "2026-04-30",
      release_date: "2026-09-29",
      last_updated: "2026-09-30",
      max_input_tokens: 922_000,
      max_context_tokens: 1_050_000,
      reasoning_required: true,
      fast_mode_eu_data_residency: true,
      cache_read_discount_rate: 0.95,
      chat_completions_unsupported: [:prediction],
      provider_capabilities: [:multi_agent_beta | @gpt_6_capabilities]
    },
    %{id: "gpt-6-sol", name: "GPT-6 Sol", input: 2.00, cached: 0.20, output: 10.00, cutoff: "2026-04-20"},
    # Luna also answers the Decisions API (see `BeamWeaver.OpenAI.DecisionModel`).
    %{
      id: "gpt-6-luna",
      name: "GPT-6 Luna",
      input: 0.10,
      cached: 0.01,
      output: 0.50,
      cutoff: "2026-05-18",
      background_windows: true,
      fast_mode_eu_data_residency: true,
      chat_completions_unsupported: [:stop],
      decision_outputs: true
    }
  ]

  @gpt_6_profiles Map.new(@gpt_6_specs, fn spec ->
                    reasoning_required? = Map.get(spec, :reasoning_required, false)
                    responses_tools_only? = Map.get(spec, :responses_tools_only, reasoning_required?)

                    chat_params =
                      cond do
                        reasoning_required? ->
                          @astra_chat_completions_params

                        responses_tools_only? ->
                          @astra_chat_completions_params ++ [:logprobs, :temperature, :top_logprobs, :top_p]

                        true ->
                          Params.chat_completions() -- [:audio, :modalities, :prompt_cache_retention]
                      end

                    chat_params = chat_params -- Map.get(spec, :chat_completions_unsupported, [])

                    responses_params =
                      if reasoning_required?,
                        do: @astra_responses_params,
                        else: Params.responses() -- [:prompt_cache_retention]

                    {responses_params, extra} =
                      if Map.get(spec, :background_windows, false) do
                        {[:background_options | responses_params],
                         %{background_completion_window_price_multipliers: %{"2h" => 0.7, "8h" => 0.6}}}
                      else
                        {responses_params, %{}}
                      end

                    {{:openai, spec.id},
                     Profile.new(
                       Map.merge(@openai_profile, %{
                         id: spec.id,
                         name: spec.name,
                         release_date: Map.get(spec, :release_date, "2026-09-22"),
                         last_updated: Map.get(spec, :last_updated, "2026-09-23"),
                         supported_params: responses_params,
                         supported_params_by_api: %{
                           responses: responses_params,
                           chat_completions: chat_params
                         },
                         max_context_tokens: Map.get(spec, :max_context_tokens, 1_050_000),
                         max_input_tokens: Map.get(spec, :max_input_tokens, 922_000),
                         audio_inputs: Map.get(spec, :audio_inputs, false),
                         video_inputs: false,
                         decision_outputs: Map.get(spec, :decision_outputs, false),
                         temperature: not reasoning_required?,
                         reasoning_effort_default: :medium,
                         reasoning_effort_levels:
                           if(reasoning_required?,
                             do: [:low, :medium, :high, :xhigh, :max],
                             else: [:none, :low, :medium, :high, :xhigh, :max]
                           ),
                         extra:
                           %{
                             frontier: true,
                             knowledge_cutoff: spec.cutoff,
                             input_price_per_mtok: spec.input,
                             cached_input_price_per_mtok: spec.cached,
                             cache_write_30m_price_per_mtok: spec.input * 1.25,
                             cache_write_12h_price_per_mtok: spec.input * 2.5,
                             output_price_per_mtok: spec.output,
                             cost_currency: "USD",
                             pricing_source_url: @pricing_source_url,
                             pricing_last_checked: Map.get(spec, :pricing_last_checked, "2026-10-19"),
                             higher_context_pricing_threshold_tokens: 272_000,
                             higher_context_input_multiplier: 2.0,
                             higher_context_output_multiplier: 1.5,
                             regional_processing_multiplier: 1.1,
                             pricing_modes: [:standard, :batch, :flex, :fast, :priority],
                             batch_price_multiplier: 0.5,
                             flex_price_multiplier: 0.5,
                             fast_mode_price_multiplier: 2.0,
                             fast_mode_service_tiers: [:fast, :priority],
                             fast_mode_eu_data_residency: Map.get(spec, :fast_mode_eu_data_residency, false),
                             unsupported_reasoning_efforts:
                               if(reasoning_required?, do: [:none, :minimal], else: [:minimal]),
                             reasoning_modes: [:standard, :pro],
                             persisted_reasoning_contexts: [:auto, :current_turn, :all_turns],
                             prompt_cache_modes: [:implicit, :explicit],
                             prompt_cache_ttl: "30m",
                             prompt_cache_write_multiplier: 1.25,
                             prompt_cache_read_discount_rate: Map.get(spec, :cache_read_discount_rate, 0.90),
                             chat_completions_tool_calling:
                               if(responses_tools_only?, do: false, else: :none_reasoning_only),
                             provider_capabilities: Map.get(spec, :provider_capabilities, @gpt_6_capabilities)
                           }
                           |> Map.merge(extra)
                           |> Map.merge(Map.get(spec, :extra, %{}))
                       })
                     )}
                  end)

  @gpt_6_cyber_profile Profile.new(
                         Map.merge(@openai_profile, %{
                           id: "gpt-6-cyber",
                           name: "GPT-6-Cyber",
                           release_date: "2026-11-05",
                           last_updated: "2026-11-05",
                           max_input_tokens: 922_000,
                           max_context_tokens: 1_050_000,
                           chat_completions_api: false,
                           temperature: false,
                           supported_params: @astra_responses_params,
                           supported_params_by_api: %{responses: @astra_responses_params, chat_completions: []},
                           extra: %{
                             availability: :trusted_access,
                             access_program: :daybreak_red,
                             input_price_per_mtok: 20.00,
                             cached_input_price_per_mtok: 2.00,
                             output_price_per_mtok: 100.00,
                             cache_write_30m_price_per_mtok: 25.00,
                             cache_write_12h_price_per_mtok: 50.00,
                             long_context_pricing: %{
                               threshold_tokens: 272_000,
                               input_price_per_mtok: 40.00,
                               cached_input_price_per_mtok: 4.00,
                               output_price_per_mtok: 150.00,
                               cache_write_30m_price_per_mtok: 50.00,
                               cache_write_12h_price_per_mtok: 100.00
                             },
                             cost_currency: "USD",
                             pricing_source_url: @pricing_source_url <> "#cyber-models",
                             pricing_last_checked: "2026-12-04"
                           }
                         })
                       )

  @gpt_6_rosalind_profile Profile.new(%{
                            provider: :openai,
                            id: "gpt-6-rosalind",
                            name: "GPT-6 Rosalind",
                            status: :active,
                            release_date: "2026-10-30",
                            last_updated: "2026-10-30",
                            responses_api: true,
                            reasoning_output: true,
                            extra: %{
                              availability: :trusted_access,
                              access_program: :rosalind_research,
                              input_price_per_mtok: 10.00,
                              cached_input_price_per_mtok: 1.00,
                              output_price_per_mtok: 50.00,
                              cache_write_30m_price_per_mtok: 12.50,
                              cache_write_12h_price_per_mtok: 25.00,
                              promotional_pricing_through: "2026-12-31",
                              higher_context_pricing_threshold_tokens: 272_000,
                              higher_context_input_multiplier: 2.0,
                              higher_context_output_multiplier: 1.5,
                              cost_currency: "USD",
                              pricing_source_url: @pricing_source_url <> "#life-sciences-models",
                              pricing_last_checked: "2026-11-19"
                            }
                          })

  @gpt_62_astra_law_profile Profile.new(%{
                              provider: :openai,
                              id: "gpt-6.2-astra-law",
                              name: "GPT-6.2 Astra for Law",
                              status: :active,
                              release_date: "2026-11-17",
                              last_updated: "2026-11-17",
                              responses_api: true,
                              reasoning_output: true,
                              temperature: false,
                              supported_params: @astra_responses_params,
                              extra: %{
                                availability: :trusted_access,
                                base_model: "gpt-6.2-astra",
                                input_price_per_mtok: 8.00,
                                cached_input_price_per_mtok: 0.40,
                                output_price_per_mtok: 40.00,
                                cache_write_30m_price_per_mtok: 10.00,
                                cache_write_12h_price_per_mtok: 20.00,
                                higher_context_pricing_threshold_tokens: 272_000,
                                higher_context_input_multiplier: 2.0,
                                higher_context_output_multiplier: 1.5,
                                cost_currency: "USD",
                                promotional_pricing_through: "2026-12-31",
                                pricing_source_url: @pricing_source_url <> "#legal-model-configurations",
                                pricing_last_checked: "2026-11-19"
                              }
                            })

  # Healthcare configurations pair a model with a harness for clinical
  # questions. They answer the Responses API only and bill at that model's
  # rates. {base model, released, input, cached input, output, cache writes priced?}
  @healthcare_specs [
    {"gpt-6.3-astra", "2026-12-11", 8.00, 0.40, 40.00, true},
    {"gpt-6.2-astra", "2026-11-24", 8.00, 0.40, 40.00, true},
    {"gpt-6.2-sol", "2026-11-24", 2.00, 0.10, 10.00, true},
    {"gpt-6-astra", "2026-11-24", 10.00, 1.00, 50.00, false},
    {"gpt-6.1-sol", "2026-11-24", 2.00, 0.10, 10.00, false},
    {"gpt-6.1-terra", "2026-12-11", 1.00, 0.05, 5.00, true},
    {"gpt-6-luna", "2026-12-11", 0.10, 0.01, 0.50, true}
  ]

  @healthcare_profiles Map.new(@healthcare_specs, fn {base, released, input, cached, output, cache_writes?} ->
                         base_profile = Map.get(@gpt_6_profiles, {:openai, base}, @openai_astra_profile)
                         id = base <> "-healthcare"

                         cache_writes =
                           if cache_writes?,
                             do: %{
                               cache_write_30m_price_per_mtok: input * 1.25,
                               cache_write_12h_price_per_mtok: input * 2.5
                             },
                             else: %{}

                         {{:openai, id},
                          Profile.new(%{
                            provider: :openai,
                            id: id,
                            name: base_profile.name <> " Healthcare",
                            status: :active,
                            release_date: released,
                            last_updated: released,
                            responses_api: true,
                            reasoning_output: true,
                            temperature: base_profile.temperature,
                            supported_params: base_profile.supported_params_by_api.responses,
                            extra:
                              Map.merge(cache_writes, %{
                                availability: :eligible_customers,
                                base_model: base,
                                input_price_per_mtok: input,
                                cached_input_price_per_mtok: cached,
                                output_price_per_mtok: output,
                                higher_context_pricing_threshold_tokens: 272_000,
                                higher_context_input_multiplier: 2.0,
                                higher_context_output_multiplier: 1.5,
                                fast_mode_price_multiplier: 2.0,
                                cost_currency: "USD",
                                promotional_pricing_through: "2026-12-31",
                                pricing_source_url: @pricing_source_url,
                                pricing_last_checked: "2026-12-19"
                              })
                          })}
                       end)

  # GPT-Image-2.5 bills at the same token rates as 2.6. Its cached input rate
  # applies only to images generated through Responses.
  @image_profiles Map.new(
                    [
                      {"gpt-image-2.6-flare", "GPT-Image-2.6 Flare", "2026-11-04", %{}},
                      {"gpt-image-2.6-sunburst", "GPT-Image-2.6 Sunburst", "2026-11-04", %{}},
                      {"gpt-image-2.5-flare", "GPT-Image-2.5 Flare", "2026-09-08",
                       %{cached_input_scope: :responses_image_generation}},
                      {"gpt-image-2.5-flare-2026-09-08", "GPT-Image-2.5 Flare", "2026-09-08",
                       %{cached_input_scope: :responses_image_generation, snapshot_of: "gpt-image-2.5-flare"}},
                      {"gpt-image-2.5-sunburst", "GPT-Image-2.5 Sunburst", "2026-09-08",
                       %{cached_input_scope: :responses_image_generation}},
                      {"gpt-image-2.5-sunburst-2026-09-08", "GPT-Image-2.5 Sunburst", "2026-09-08",
                       %{cached_input_scope: :responses_image_generation, snapshot_of: "gpt-image-2.5-sunburst"}}
                    ],
                    fn {id, name, released, extra} ->
                      {{:openai, id},
                       Profile.new(%{
                         provider: :openai,
                         id: id,
                         name: name,
                         status: :active,
                         release_date: released,
                         last_updated: released,
                         image_inputs: true,
                         image_url_inputs: true,
                         text_outputs: false,
                         image_outputs: true,
                         usage_metadata: true,
                         extra:
                           Map.merge(extra, %{
                             api_family: :images,
                             cost_currency: "USD",
                             pricing_source_url: @pricing_source_url,
                             pricing_last_checked: "2026-12-19",
                             batch_price_multiplier: 0.5,
                             text_input_price_per_mtok: 5.00,
                             cached_text_input_price_per_mtok: 1.25,
                             image_input_price_per_mtok: 8.00,
                             cached_image_input_price_per_mtok: 2.00,
                             image_output_price_per_mtok: 30.00
                           })
                       })}
                    end
                  )

  # Specialized configurations that the pricing page lists without a model
  # page: Responses only, for organizations OpenAI approves. Their limits are
  # not published. {id, name, base model, released, access program, input,
  # cached input, output, long-context rates published?}
  @specialized_specs [
    {"gpt-6-astra-law", "GPT-6 Astra for Law", "gpt-6-astra", nil, nil, 10.00, 1.00, 50.00, true},
    {"gpt-rosalind-research", "GPT-Rosalind Research", nil, "2026-09-08", :rosalind_research, 5.00, 0.50, 25.00, false},
    {"gpt-rosalind-discovery", "GPT-Rosalind Discovery", nil, nil, :rosalind_research, 5.00, 0.50, 25.00, false}
  ]

  @specialized_profiles Map.new(@specialized_specs, fn {id, name, base, released, program, input, cached, output,
                                                        long_context?} ->
                          long_context =
                            if long_context?,
                              do: %{
                                higher_context_pricing_threshold_tokens: 272_000,
                                higher_context_input_multiplier: 2.0,
                                higher_context_output_multiplier: 1.5
                              },
                              else: %{}

                          {{:openai, id},
                           Profile.new(%{
                             provider: :openai,
                             id: id,
                             name: name,
                             status: :active,
                             release_date: released,
                             last_updated: released || "2026-12-19",
                             responses_api: true,
                             reasoning_output: true,
                             temperature: false,
                             supported_params: @astra_responses_params,
                             extra:
                               long_context
                               |> Map.merge(%{
                                 availability: :trusted_access,
                                 input_price_per_mtok: input,
                                 cached_input_price_per_mtok: cached,
                                 output_price_per_mtok: output,
                                 cost_currency: "USD",
                                 pricing_source_url: @pricing_source_url,
                                 pricing_last_checked: "2026-12-19"
                               })
                               |> then(&if(base, do: Map.put(&1, :base_model, base), else: &1))
                               |> then(&if(program, do: Map.put(&1, :access_program, program), else: &1))
                               |> then(
                                 &if(id == "gpt-6-astra-law",
                                   do: Map.put(&1, :promotional_pricing_through, "2026-12-31"),
                                   else: &1
                                 )
                               )
                           })}
                        end)

  # `chat-latest` follows the Instant model ChatGPT serves, so what answers
  # can change without notice. OpenAI recommends a named model for production.
  @chat_latest_profile Profile.new(
                         Map.merge(@openai_profile, %{
                           id: "chat-latest",
                           name: "Chat Latest",
                           last_updated: "2026-11-24",
                           max_context_tokens: 400_000,
                           max_input_tokens: 272_000,
                           max_output_tokens: 128_000,
                           reasoning_output: false,
                           supported_params: Params.responses(),
                           supported_params_by_api: %{
                             responses: Params.responses(),
                             chat_completions: Params.chat_completions()
                           },
                           extra: %{
                             moving_alias: true,
                             recommended_for_production: false,
                             batch_api: false,
                             knowledge_cutoff: "2026-04-20",
                             input_price_per_mtok: 5.00,
                             cached_input_price_per_mtok: 0.50,
                             output_price_per_mtok: 30.00,
                             cost_currency: "USD",
                             pricing_source_url: "https://developers.openai.com/api/docs/models/chat-latest",
                             pricing_last_checked: "2026-12-19"
                           }
                         })
                       )

  @openai_5_6_specs [
    %{
      id: "gpt-5.6-sol",
      name: "GPT-5.6 Sol",
      max_input_tokens: 922_000,
      max_context_tokens: 1_050_000,
      input: 5.00,
      cached: 0.50,
      output: 30.00,
      extra: %{
        pricing_last_checked: "2026-12-04",
        # Published calendar dates, at UTC day granularity for historical estimates.
        pricing_history: [
          %{
            effective_at: "2026-08-21T00:00:00Z",
            input_price_per_mtok: 4.00,
            cached_input_price_per_mtok: 0.40,
            output_price_per_mtok: 20.00,
            cache_write_30m_price_per_mtok: 5.00,
            cache_write_12h_price_per_mtok: 10.00
          },
          %{
            effective_at: "2026-11-30T00:00:00Z",
            input_price_per_mtok: 5.00,
            cached_input_price_per_mtok: 0.50,
            output_price_per_mtok: 30.00,
            cache_write_30m_price_per_mtok: 6.25,
            cache_write_12h_price_per_mtok: 12.50
          }
        ],
        higher_context_pricing_threshold_tokens: 272_000,
        higher_context_input_multiplier: 2.0,
        higher_context_output_multiplier: 1.5,
        regional_processing_multiplier: 1.1
      }
    },
    %{
      id: "gpt-5.6-terra",
      name: "GPT-5.6 Terra",
      max_input_tokens: 922_000,
      max_context_tokens: 1_050_000,
      input: 2.00,
      cached: 0.20,
      output: 12.00
    },
    %{
      id: "gpt-5.6-luna",
      name: "GPT-5.6 Luna",
      max_input_tokens: 922_000,
      max_context_tokens: 1_050_000,
      input: 0.20,
      cached: 0.02,
      output: 1.20
    }
  ]

  @openai_frontier_specs [
    %{
      id: "gpt-5.5",
      name: "GPT-5.5",
      max_input: 1_050_000,
      input: 5.00,
      cached: 0.50,
      output: 30.00,
      efforts: [:none, :low, :medium, :high, :xhigh],
      long_context: true
    },
    %{
      id: "gpt-5.5-pro",
      name: "GPT-5.5 Pro",
      max_input: 1_050_000,
      input: 30.00,
      output: 180.00,
      efforts: [:medium, :high, :xhigh],
      chat: false,
      streaming: false,
      long_context: true
    },
    %{
      id: "gpt-5.4",
      name: "GPT-5.4",
      max_input: 1_050_000,
      input: 2.50,
      cached: 0.25,
      output: 15.00,
      efforts: [:none, :low, :medium, :high, :xhigh],
      long_context: true
    },
    %{
      id: "gpt-5.4-pro",
      name: "GPT-5.4 Pro",
      max_input: 1_050_000,
      input: 30.00,
      output: 180.00,
      efforts: [:medium, :high, :xhigh],
      chat: false,
      structured_output: false,
      long_context: true
    },
    %{
      id: "gpt-5.4-mini",
      name: "GPT-5.4 mini",
      max_input: 272_000,
      max_context: 400_000,
      input: 0.75,
      cached: 0.075,
      output: 4.50,
      efforts: [:none, :low, :medium, :high, :xhigh]
    }
  ]

  @gpt_56_cyber_profile Profile.new(
                          Map.merge(@openai_profile, %{
                            id: "gpt-5.6-cyber",
                            name: "GPT-5.6 Cyber",
                            max_context_tokens: 400_000,
                            max_input_tokens: 272_000,
                            max_output_tokens: 128_000,
                            chat_completions_api: false,
                            temperature: false,
                            supported_params: @astra_responses_params,
                            supported_params_by_api: %{responses: @astra_responses_params, chat_completions: []},
                            extra: %{
                              availability: :trusted_access,
                              access_program: :daybreak_red,
                              input_price_per_mtok: 12.50,
                              cached_input_price_per_mtok: 1.25,
                              output_price_per_mtok: 75.00,
                              cache_write_30m_price_per_mtok: 15.625,
                              cache_write_12h_price_per_mtok: 31.25,
                              higher_context_pricing_threshold_tokens: 272_000,
                              higher_context_input_multiplier: 2.0,
                              higher_context_output_multiplier: 1.5,
                              cost_currency: "USD",
                              pricing_source_url: @pricing_source_url,
                              pricing_last_checked: "2026-12-04"
                            }
                          })
                        )

  @openai_frontier_ids MapSet.new(
                         [
                           @openai_astra_profile.id,
                           @gpt_6_cyber_profile.id,
                           @gpt_56_cyber_profile.id,
                           @gpt_6_rosalind_profile.id,
                           @gpt_62_astra_law_profile.id
                         ] ++
                           Enum.map(@healthcare_specs, &(elem(&1, 0) <> "-healthcare")) ++
                           Enum.map(@specialized_specs, &elem(&1, 0)) ++
                           Enum.map(@gpt_6_specs, & &1.id) ++
                           Enum.map(@openai_5_6_specs, & &1.id) ++
                           Enum.map(@openai_frontier_specs, & &1.id)
                       )

  @openai_5_6_profiles Map.new(
                         @openai_5_6_specs,
                         fn spec ->
                           pricing = %{
                             input_price_per_mtok: spec.input,
                             cached_input_price_per_mtok: spec.cached,
                             cache_write_30m_price_per_mtok: spec.input * 1.25,
                             cache_write_12h_price_per_mtok: spec.input * 2.5,
                             output_price_per_mtok: spec.output,
                             cost_currency: "USD",
                             pricing_source_url: @pricing_source_url
                           }

                           {{:openai, spec.id},
                            Profile.new(
                              Map.merge(@openai_profile, %{
                                id: spec.id,
                                name: spec.name,
                                release_date: "2026-07-09",
                                last_updated: "2026-08-27",
                                supported_params: Params.responses(),
                                supported_params_by_api: %{
                                  responses: Params.responses(),
                                  chat_completions: Params.chat_completions()
                                },
                                max_input_tokens: Map.get(spec, :max_input_tokens, 1_050_000),
                                max_context_tokens: Map.get(spec, :max_context_tokens),
                                reasoning_effort_default: :medium,
                                reasoning_effort_levels: [:none, :low, :medium, :high, :xhigh, :max],
                                extra:
                                  Map.merge(
                                    %{
                                      frontier: true,
                                      pricing_modes: [:standard, :batch, :flex, :fast, :priority],
                                      batch_price_multiplier: 0.5,
                                      flex_price_multiplier: 0.5,
                                      fast_mode_price_multiplier: 2.0,
                                      fast_mode_service_tiers: [:fast, :priority],
                                      reasoning_modes: [:standard, :pro],
                                      persisted_reasoning_contexts: [:auto, :current_turn, :all_turns],
                                      prompt_cache_modes: [:implicit, :explicit],
                                      prompt_cache_ttl: "30m",
                                      prompt_cache_write_multiplier: 1.25,
                                      prompt_cache_read_discount_rate: 0.90,
                                      provider_capabilities: [
                                        :programmatic_tool_calling,
                                        :multi_agent_beta,
                                        :explicit_prompt_caching,
                                        :persisted_reasoning,
                                        :pro_reasoning_mode,
                                        :original_image_detail
                                      ]
                                    }
                                    |> Map.merge(pricing),
                                    Map.get(spec, :extra, %{})
                                  )
                              })
                            )}
                         end
                       )

  @openai_frontier_profiles Map.new(
                              @openai_frontier_specs,
                              fn spec ->
                                chat? = Map.get(spec, :chat, true)
                                long_context? = Map.get(spec, :long_context, false)

                                pricing = %{
                                  input_price_per_mtok: spec.input,
                                  output_price_per_mtok: spec.output,
                                  cost_currency: "USD",
                                  pricing_source_url: @pricing_source_url,
                                  regional_processing_multiplier: 1.1,
                                  batch_price_multiplier: 0.5
                                }

                                pricing =
                                  if Map.has_key?(spec, :cached),
                                    do: Map.put(pricing, :cached_input_price_per_mtok, spec.cached),
                                    else: pricing

                                pricing =
                                  if long_context? do
                                    Map.merge(pricing, %{
                                      higher_context_pricing_threshold_tokens: 272_000,
                                      higher_context_input_multiplier: 2.0,
                                      higher_context_output_multiplier: 1.5
                                    })
                                  else
                                    pricing
                                  end

                                params_by_api =
                                  if chat?,
                                    do: %{responses: Params.responses(), chat_completions: Params.chat_completions()},
                                    else: %{responses: Params.responses()}

                                {{:openai, spec.id},
                                 Profile.new(
                                   Map.merge(@openai_profile, %{
                                     id: spec.id,
                                     name: spec.name,
                                     last_updated: "2026-08-27",
                                     chat_completions_api: chat?,
                                     structured_output: Map.get(spec, :structured_output, true),
                                     structured_output_with_tools: Map.get(spec, :structured_output_with_tools, true),
                                     streaming: Map.get(spec, :streaming, true),
                                     supported_params: Params.responses(),
                                     supported_params_by_api: params_by_api,
                                     max_input_tokens: spec.max_input,
                                     max_context_tokens: Map.get(spec, :max_context),
                                     max_output_tokens: Map.get(spec, :max_output, 128_000),
                                     reasoning_output: Map.get(spec, :reasoning, true),
                                     reasoning_effort_levels: spec.efforts,
                                     extra: Map.put(pricing, :frontier, true)
                                   })
                                 )}
                              end
                            )

  @openai_retired_models %{
    "gpt-5-chat-latest" => %{status: :retired, shutdown_date: "2026-07-23", replacement: "gpt-5.6-sol"},
    "gpt-5-chat" => %{status: :retired, shutdown_date: "2026-07-23", replacement: "gpt-5.6-sol"},
    "gpt-5-codex" => %{status: :retired, shutdown_date: "2026-07-23", replacement: "gpt-5.6-sol"},
    "gpt-5.1-chat-latest" => %{status: :retired, shutdown_date: "2026-07-23", replacement: "gpt-5.6-sol"},
    "gpt-5.1-codex" => %{status: :retired, shutdown_date: "2026-07-23", replacement: "gpt-5.6-sol"},
    "gpt-5.1-codex-max" => %{status: :retired, shutdown_date: "2026-07-23", replacement: "gpt-5.6-sol"},
    "gpt-5.2-codex" => %{status: :retired, shutdown_date: "2026-07-23", replacement: "gpt-5.6-sol"},
    "o3-deep-research" => %{status: :retired, shutdown_date: "2026-07-23", replacement: "gpt-5.6-sol"},
    "o3-deep-research-2025-06-26" => %{status: :retired, shutdown_date: "2026-07-23", replacement: "gpt-5.6-sol"},
    "o4-mini-deep-research" => %{status: :retired, shutdown_date: "2026-07-23", replacement: "gpt-5.6-sol"},
    "o4-mini-deep-research-2025-06-26" => %{status: :retired, shutdown_date: "2026-07-23", replacement: "gpt-5.6-sol"},
    "computer-use-preview" => %{status: :retired, shutdown_date: "2026-07-23", replacement: "gpt-5.6-terra"},
    "computer-use-preview-2025-03-11" => %{status: :retired, shutdown_date: "2026-07-23", replacement: "gpt-5.6-terra"},
    "gpt-4o-mini-search-preview" => %{status: :retired, shutdown_date: "2026-07-23", replacement: "gpt-5.6-terra"},
    "gpt-4o-mini-search-preview-2025-03-11" => %{
      status: :retired,
      shutdown_date: "2026-07-23",
      replacement: "gpt-5.6-terra"
    },
    "gpt-4o-search-preview" => %{status: :retired, shutdown_date: "2026-07-23", replacement: "gpt-5.6-terra"},
    "gpt-4o-search-preview-2025-03-11" => %{status: :retired, shutdown_date: "2026-07-23", replacement: "gpt-5.6-terra"},
    "gpt-5.1-codex-mini" => %{status: :retired, shutdown_date: "2026-07-23", replacement: "gpt-5.6-terra"},
    "gpt-5.2-chat-latest" => %{status: :retired, shutdown_date: "2026-08-10", replacement: "gpt-5.6-sol"},
    "gpt-5.3-chat-latest" => %{status: :retired, shutdown_date: "2026-08-10", replacement: "gpt-5.6-sol"},
    "chatgpt-4o-latest" => %{status: :retired, shutdown_date: "2026-02-17", replacement: "gpt-6-luna"},
    "codex-mini-latest" => %{status: :retired, shutdown_date: "2026-02-12", replacement: "gpt-6-sol"},
    "o1-preview" => %{status: :retired, shutdown_date: "2025-07-28", replacement: "gpt-6-sol"},
    "o1-preview-2024-09-12" => %{status: :retired, shutdown_date: "2025-07-28", replacement: "gpt-6-sol"},
    "o1-mini" => %{status: :retired, shutdown_date: "2025-10-27", replacement: "gpt-6-luna"},
    "o1-mini-2024-09-12" => %{status: :retired, shutdown_date: "2025-10-27", replacement: "gpt-6-luna"},
    "gpt-4.5-preview" => %{status: :retired, shutdown_date: "2025-07-14", replacement: "gpt-6-sol"},
    "gpt-4.5-preview-2025-02-27" => %{status: :retired, shutdown_date: "2025-07-14", replacement: "gpt-6-sol"},
    "gpt-5" => %{status: :retired, shutdown_date: "2026-12-11", replacement: "gpt-6.2-sol"},
    "gpt-5-2025-08-07" => %{status: :retired, shutdown_date: "2026-12-11", replacement: "gpt-6.2-sol"},
    "gpt-5-pro" => %{status: :retired, shutdown_date: "2026-12-11", replacement: "gpt-6.2-sol"},
    "gpt-5-pro-2025-10-06" => %{status: :retired, shutdown_date: "2026-12-11", replacement: "gpt-6.2-sol"},
    "o3" => %{status: :retired, shutdown_date: "2026-12-11", replacement: "gpt-6.2-sol"},
    "o3-2025-04-16" => %{status: :retired, shutdown_date: "2026-12-11", replacement: "gpt-6.2-sol"},
    "o3-pro" => %{status: :retired, shutdown_date: "2026-12-11", replacement: "gpt-6.2-sol"},
    "o3-pro-2025-06-10" => %{status: :retired, shutdown_date: "2026-12-11", replacement: "gpt-6.2-sol"},
    "gpt-5-mini" => %{status: :retired, shutdown_date: "2026-12-11", replacement: "gpt-6.1-terra"},
    "gpt-5-mini-2025-08-07" => %{status: :retired, shutdown_date: "2026-12-11", replacement: "gpt-6.1-terra"},
    "gpt-5-nano" => %{status: :retired, shutdown_date: "2026-12-11", replacement: "gpt-6-luna"},
    "gpt-5-nano-2025-08-07" => %{status: :retired, shutdown_date: "2026-12-11", replacement: "gpt-6-luna"},
    "gpt-3.5-turbo" => %{status: :retired, shutdown_date: "2026-10-23", replacement: "gpt-5.6-terra"},
    "gpt-3.5-turbo-0125" => %{status: :retired, shutdown_date: "2026-10-23", replacement: "gpt-5.6-terra"},
    "o4-mini" => %{status: :retired, shutdown_date: "2026-10-23", replacement: "gpt-5.6-terra"},
    "o4-mini-2025-04-16" => %{status: :retired, shutdown_date: "2026-10-23", replacement: "gpt-5.6-terra"},
    "gpt-4" => %{status: :retired, shutdown_date: "2026-10-23", replacement: "gpt-5.6-sol"},
    "gpt-4-0613" => %{status: :retired, shutdown_date: "2026-10-23", replacement: "gpt-5.6-sol"},
    "gpt-4-1106-preview" => %{status: :retired, shutdown_date: "2026-10-23", replacement: "gpt-5.6-sol"},
    "gpt-4-turbo" => %{status: :retired, shutdown_date: "2026-10-23", replacement: "gpt-5.6-sol"},
    "gpt-4-turbo-2024-04-09" => %{status: :retired, shutdown_date: "2026-10-23", replacement: "gpt-5.6-sol"},
    "gpt-4o-2024-05-13" => %{status: :retired, shutdown_date: "2026-10-23", replacement: "gpt-5.6-sol"},
    "o1" => %{status: :retired, shutdown_date: "2026-10-23", replacement: "gpt-5.6-sol"},
    "o1-2024-12-17" => %{status: :retired, shutdown_date: "2026-10-23", replacement: "gpt-5.6-sol"},
    "o1-pro" => %{status: :retired, shutdown_date: "2026-10-23", replacement: "gpt-5.6-sol"},
    "o1-pro-2025-03-19" => %{status: :retired, shutdown_date: "2026-10-23", replacement: "gpt-5.6-sol"},
    "o3-mini" => %{status: :retired, shutdown_date: "2026-10-23", replacement: "gpt-5.6-sol"},
    "o3-mini-2025-01-31" => %{status: :retired, shutdown_date: "2026-10-23", replacement: "gpt-5.6-sol"},
    "gpt-4.1-nano" => %{status: :retired, shutdown_date: "2026-10-23", replacement: "gpt-5.6-luna"},
    "gpt-4.1-nano-2025-04-14" => %{status: :retired, shutdown_date: "2026-10-23", replacement: "gpt-5.6-luna"}
  }

  @openai_scheduled_models %{
    "gpt-5.4-nano-2026-03-17" => %{status: :deprecated, shutdown_date: "2027-04-01", replacement: "gpt-6-luna"},
    "gpt-4o" => %{status: :deprecated, shutdown_date: "2027-01-14", replacement: "gpt-6-luna"},
    "gpt-4o-2024-08-06" => %{status: :deprecated, shutdown_date: "2027-01-14", replacement: "gpt-6-luna"},
    "gpt-4o-2024-11-20" => %{status: :deprecated, shutdown_date: "2027-01-14", replacement: "gpt-6-luna"},
    "gpt-4o-mini" => %{status: :deprecated, shutdown_date: "2027-01-14", replacement: "gpt-6-luna"},
    "gpt-4o-mini-2024-07-18" => %{status: :deprecated, shutdown_date: "2027-01-14", replacement: "gpt-6-luna"},
    "gpt-4.1" => %{status: :deprecated, shutdown_date: "2027-01-14", replacement: "gpt-6-luna"},
    "gpt-4.1-2025-04-14" => %{status: :deprecated, shutdown_date: "2027-01-14", replacement: "gpt-6-luna"},
    "gpt-4.1-mini" => %{status: :deprecated, shutdown_date: "2027-01-14", replacement: "gpt-6-luna"},
    "gpt-4.1-mini-2025-04-14" => %{status: :deprecated, shutdown_date: "2027-01-14", replacement: "gpt-6-luna"},
    "gpt-5.3-codex" => %{status: :deprecated, shutdown_date: "2027-04-01", replacement: "gpt-6.2-sol"},
    "gpt-5.1" => %{status: :deprecated, shutdown_date: "2027-04-01", replacement: "gpt-6.2-sol"},
    "gpt-5.1-2025-11-13" => %{status: :deprecated, shutdown_date: "2027-04-01", replacement: "gpt-6.2-sol"},
    "gpt-5.4-nano" => %{status: :deprecated, shutdown_date: "2027-04-01", replacement: "gpt-6-luna"}
  }

  @openai_chat_aliases %{
    "gpt-5.6" => "gpt-5.6-sol"
  }

  @daybreak_blue_models ~w(gpt-6.3-astra gpt-6.2-astra gpt-6.2-sol gpt-6.1-sol gpt-6.1-terra gpt-6-astra gpt-6-sol
                           gpt-6-luna gpt-5.6-sol gpt-5.6-terra gpt-5.6-luna)
  @deprecated_daybreak_models %{
    "gpt-daybreak-blue-latest" => %{replacement: "gpt-6-sol"},
    "gpt-daybreak-red-latest" => %{replacement: "gpt-5.6-cyber"},
    "gpt-5.5-cyber-preview" => %{replacement: "gpt-5.6-cyber", shutdown_date: "2027-02-01"}
  }

  @openai_non_frontier_replacements %{
    "gpt-5.3-codex" => "gpt-5.5",
    "gpt-5.2-codex" => "gpt-5.5",
    "gpt-5.1-codex" => "gpt-5.5",
    "gpt-5.2-pro" => "gpt-5.5-pro",
    "gpt-5.1-pro" => "gpt-5.5-pro",
    "gpt-5-pro" => "gpt-5.5-pro",
    "gpt-5.2" => "gpt-5.5",
    "gpt-5.1" => "gpt-5.5",
    "gpt-4.1-mini" => "gpt-5.4-mini",
    "gpt-4o-mini" => "gpt-5.4-mini",
    "gpt-4o" => "gpt-5.4",
    "o3-pro" => "gpt-5.5-pro"
  }

  @profiles %{
              {:openai, @openai_astra_profile.id} => @openai_astra_profile,
              {:openai, @gpt_6_cyber_profile.id} => @gpt_6_cyber_profile,
              {:openai, @gpt_56_cyber_profile.id} => @gpt_56_cyber_profile,
              {:openai, @gpt_6_rosalind_profile.id} => @gpt_6_rosalind_profile,
              {:openai, @gpt_62_astra_law_profile.id} => @gpt_62_astra_law_profile
            }
            |> Map.merge(@image_profiles)
            |> Map.merge(@healthcare_profiles)
            |> Map.merge(@specialized_profiles)
            |> Map.put({:openai, @chat_latest_profile.id}, @chat_latest_profile)
            |> Map.merge(@gpt_6_profiles)
            |> Map.merge(@openai_5_6_profiles)
            |> Map.merge(@openai_frontier_profiles)
            |> Map.merge(%{
              {:openai, "text-embedding-3-small"} =>
                Profile.new(%{
                  provider: :openai,
                  id: "text-embedding-3-small",
                  name: "Text embedding 3 small",
                  supported_params: Params.embedding(),
                  max_input_tokens: 8_191,
                  tokenizer: :cl100k_base,
                  extra: %{
                    embedding_dimensions: 1536,
                    input_price_per_mtok: 0.02,
                    output_price_per_mtok: 0.0,
                    cost_currency: "USD",
                    pricing_source_url: @pricing_source_url
                  }
                }),
              {:openai, "text-embedding-3-large"} =>
                Profile.new(%{
                  provider: :openai,
                  id: "text-embedding-3-large",
                  name: "Text embedding 3 large",
                  supported_params: Params.embedding(),
                  max_input_tokens: 8_191,
                  tokenizer: :cl100k_base,
                  extra: %{
                    embedding_dimensions: 3072,
                    input_price_per_mtok: 0.13,
                    output_price_per_mtok: 0.0,
                    cost_currency: "USD",
                    pricing_source_url: @pricing_source_url
                  }
                })
            })
  @profiles Map.new(@profiles, fn {key, profile} ->
              extra = Map.put_new(profile.extra, :pricing_last_checked, "2026-10-19")

              extra =
                if profile.id in ["gpt-6-astra", "gpt-6.1-sol"] do
                  Map.merge(extra, %{
                    ultrafast_price_multiplier: 6.0,
                    pricing_modes: [:standard, :batch, :flex, :fast, :priority, :ultrafast]
                  })
                else
                  extra
                end

              extra =
                if profile.id in ["gpt-5.6-terra", "gpt-5.6-luna"] do
                  Map.merge(extra, %{
                    higher_context_pricing_threshold_tokens: 272_000,
                    higher_context_input_multiplier: 2.0,
                    higher_context_output_multiplier: 1.5
                  })
                else
                  extra
                end

              extra =
                if profile.id in @daybreak_blue_models, do: Map.put(extra, :access_program, :daybreak_blue), else: extra

              profile = %{profile | extra: extra}

              {key, profile}
            end)
  @unavailable_models @openai_scheduled_models
                      |> Map.merge(@openai_retired_models)
                      |> Map.merge(@deprecated_daybreak_models)

  def profiles, do: Map.values(@profiles)

  @doc false
  def validate_model(model) when is_map_key(@unavailable_models, model),
    do:
      ProfileRegistry.deprecated_error(
        :openai,
        model,
        "OpenAI model is deprecated or retired",
        @unavailable_models[model]
      )

  def validate_model(_model), do: :ok

  def resolve(model) when is_map_key(@unavailable_models, model), do: validate_model(model)

  def resolve(model) do
    cond do
      model == "text-embedding-ada-002" ->
        {:error,
         Error.new(:unsupported_model, "OpenAI embedding model is not in the supported set", %{
           provider: :openai,
           model: model,
           replacement: "text-embedding-3-small",
           expected: "openai:text-embedding-3-small"
         })}

      canonical_id = @openai_chat_aliases[model] ->
        ProfileRegistry.fetch_alias(@profiles, :openai, model, canonical_id)

      restricted_chat_model?(model) and not MapSet.member?(@openai_frontier_ids, model) and
          not Map.has_key?(@image_profiles, {:openai, model}) ->
        non_frontier_model_error(model)

      true ->
        ProfileRegistry.fetch_or_fallback(@profiles, :openai, model)
    end
  end

  defp non_frontier_model_error(model) do
    lifecycle = Map.get(@openai_scheduled_models, model, %{})
    replacement = Map.get(lifecycle, :replacement, Map.get(@openai_non_frontier_replacements, model, "gpt-6.1-sol"))

    {:error,
     Error.new(
       :unsupported_model,
       "OpenAI chat model is not in the supported frontier set",
       %{
         provider: :openai,
         model: model,
         replacement: replacement,
         expected: "openai:#{replacement}",
         supported: MapSet.to_list(@openai_frontier_ids) |> Enum.sort()
       }
       |> Map.merge(lifecycle)
     )}
  end

  defp restricted_chat_model?(model), do: is_binary(model) and String.match?(model, ~r/^(gpt-|o\d)/)
end
