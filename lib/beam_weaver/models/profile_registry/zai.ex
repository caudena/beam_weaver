defmodule BeamWeaver.Models.ProfileRegistry.ZAI do
  @moduledoc false

  alias BeamWeaver.Core.Error
  alias BeamWeaver.Models.Profile
  alias BeamWeaver.Models.ProfileRegistry.Params

  @pricing_source_url "https://docs.z.ai/guides/overview/pricing"

  @common_profile %{
    status: :active,
    max_input_tokens: 1_000_000,
    max_output_tokens: 131_072,
    text_inputs: true,
    text_outputs: true,
    reasoning_output: true,
    tool_calling: true,
    tool_choice: true,
    parallel_tool_calls: true,
    structured_output: true,
    streaming: true,
    usage_metadata: true,
    chat_completions_api: true,
    supported_params: Params.zai(),
    supported_params_by_api: %{chat_completions: Params.zai()},
    tokenizer: nil
  }

  @common_extra %{
    api_family: :chat_completions,
    openai_compatible: true,
    json_mode_only: true,
    tool_stream: true,
    x_log_id_header: "x-log-id",
    cost_currency: "USD",
    pricing_source_url: @pricing_source_url,
    pricing_last_checked: "2026-12-19",
    tool_pricing: %{web_search: %{price_per_request: 0.01}}
  }

  # GLM-5.4 reads text, images, video and files, thinks on every request, and
  # keeps replayed reasoning in context unless a request sets
  # `thinking: %{type: "enabled", clear_thinking: true}`.
  @glm_5_4 Profile.new(
             Map.merge(@common_profile, %{
               provider: :zai,
               id: "glm-5.4",
               name: "GLM-5.4",
               release_date: "2026-11-23",
               last_updated: "2026-12-19",
               image_inputs: true,
               image_url_inputs: true,
               video_inputs: true,
               pdf_inputs: true,
               attachment: true,
               reasoning_effort_levels: [:low, :high, :max],
               reasoning_effort_default: :max,
               extra:
                 Map.merge(@common_extra, %{
                   thinking_modes: [:enabled],
                   clear_thinking_default: false,
                   default_max_tokens: 65_536,
                   native_multimodal: true,
                   input_price_per_mtok: 1.40,
                   cached_input_price_per_mtok: 0.26,
                   output_price_per_mtok: 4.40
                 })
             })
           )

  @glm_5_3 Profile.new(
             Map.merge(@common_profile, %{
               provider: :zai,
               id: "glm-5.3",
               name: "GLM-5.3",
               release_date: "2026-08-18",
               last_updated: "2026-08-27",
               reasoning_effort_levels: [:low, :high, :max],
               reasoning_effort_default: :max,
               extra:
                 Map.merge(@common_extra, %{
                   thinking_modes: [:enabled],
                   input_price_per_mtok: 1.40,
                   cached_input_price_per_mtok: 0.26,
                   output_price_per_mtok: 4.40
                 })
             })
           )

  @glm_5_3_flash Profile.new(
                   Map.merge(@common_profile, %{
                     provider: :zai,
                     id: "glm-5.3-flash",
                     name: "GLM-5.3-Flash",
                     release_date: "2026-08-26",
                     last_updated: "2026-09-29",
                     image_inputs: true,
                     image_url_inputs: true,
                     video_inputs: true,
                     pdf_inputs: true,
                     attachment: true,
                     reasoning_effort_levels: [:low, :high, :max],
                     reasoning_effort_default: :max,
                     extra:
                       Map.merge(@common_extra, %{
                         thinking_modes: [:enabled],
                         native_multimodal: true,
                         input_price_per_mtok: 0.15,
                         cached_input_price_per_mtok: 0.03,
                         output_price_per_mtok: 0.50,
                         pricing_history: [
                           %{
                             effective_at: "2026-08-26T00:00:00Z",
                             input_price_per_mtok: 0.075,
                             cached_input_price_per_mtok: 0.015,
                             output_price_per_mtok: 0.25
                           },
                           %{
                             effective_at: "2026-09-09T16:00:00Z",
                             input_price_per_mtok: 0.15,
                             cached_input_price_per_mtok: 0.03,
                             output_price_per_mtok: 0.50
                           }
                         ],
                         promotional_pricing_through: "2026-09-09T24:00:00+08:00",
                         regular_input_price_per_mtok: 0.15,
                         regular_cached_input_price_per_mtok: 0.03,
                         regular_output_price_per_mtok: 0.50
                       })
                   })
                 )

  @glm_5_3_flashx Profile.new(
                    Map.merge(@common_profile, %{
                      provider: :zai,
                      id: "glm-5.3-flashx",
                      name: "GLM-5.3-FlashX",
                      last_updated: "2026-10-10",
                      image_inputs: true,
                      image_url_inputs: true,
                      video_inputs: true,
                      pdf_inputs: true,
                      attachment: true,
                      reasoning_effort_levels: [:low, :high, :max],
                      reasoning_effort_default: :max,
                      extra:
                        Map.merge(@common_extra, %{
                          thinking_modes: [:enabled],
                          native_multimodal: true,
                          input_price_per_mtok: 0.37,
                          cached_input_price_per_mtok: 0.075,
                          output_price_per_mtok: 1.25
                        })
                    })
                  )

  @glm_5_3_flashx_legal %{
    @glm_5_3_flashx
    | id: "glm-5.3-flashx-legal",
      name: "GLM-5.3-FlashX-Legal",
      release_date: "2026-11-02",
      last_updated: "2026-11-12",
      extra: @glm_5_3_flashx.extra
  }

  @glm_5_2 Profile.new(
             Map.merge(@common_profile, %{
               provider: :zai,
               id: "glm-5.2",
               name: "GLM-5.2",
               release_date: "2026-06-16",
               last_updated: "2026-08-27",
               reasoning_effort_levels: [:max, :xhigh, :high, :medium, :low, :minimal, :none],
               extra:
                 Map.merge(@common_extra, %{
                   thinking_modes: [:enabled, :disabled],
                   input_price_per_mtok: 1.40,
                   cached_input_price_per_mtok: 0.26,
                   output_price_per_mtok: 4.40
                 })
             })
           )

  # GLM-5.1 and the older models have a 200K context, take no reasoning effort
  # (Z.ai accepts one and ignores it), and can turn thinking off.
  @earlier_profile Map.merge(@common_profile, %{
                     max_input_tokens: 200_000,
                     last_updated: "2026-10-10",
                     supported_params: Params.zai() -- [:reasoning_effort],
                     supported_params_by_api: %{chat_completions: Params.zai() -- [:reasoning_effort]}
                   })

  @earlier_extra Map.merge(@common_extra, %{thinking_modes: [:enabled, :disabled]})

  @earlier_models [
    {"glm-5.1", "GLM-5.1",
     %{input_price_per_mtok: 1.40, cached_input_price_per_mtok: 0.26, output_price_per_mtok: 4.40}},
    {"glm-5", "GLM-5", %{input_price_per_mtok: 1.00, cached_input_price_per_mtok: 0.20, output_price_per_mtok: 3.20}},
    {"glm-4.7", "GLM-4.7",
     %{input_price_per_mtok: 0.60, cached_input_price_per_mtok: 0.11, output_price_per_mtok: 2.20}},
    {"glm-4.6", "GLM-4.6",
     %{input_price_per_mtok: 0.60, cached_input_price_per_mtok: 0.11, output_price_per_mtok: 2.20}}
  ]

  @profiles Map.new(
              [
                {{:zai, "glm-5.4"}, @glm_5_4},
                {{:zai, "glm-5.3"}, @glm_5_3},
                {{:zai, "glm-5.3-flash"}, @glm_5_3_flash},
                {{:zai, "glm-5.3-flashx"}, @glm_5_3_flashx},
                {{:zai, "glm-5.3-flashx-legal"}, @glm_5_3_flashx_legal},
                {{:zai, "glm-5.2"}, @glm_5_2}
              ] ++
                for {id, name, pricing} <- @earlier_models do
                  {{:zai, id},
                   Profile.new(
                     Map.merge(@earlier_profile, %{
                       provider: :zai,
                       id: id,
                       name: name,
                       extra: Map.merge(@earlier_extra, pricing)
                     })
                   )}
                end
            )

  @supported_models @profiles |> Map.keys() |> Enum.map(fn {:zai, id} -> id end) |> Enum.sort(:desc)

  def profiles, do: Map.values(@profiles)

  def resolve(model) do
    case Map.fetch(@profiles, {:zai, model}) do
      {:ok, profile} ->
        {:ok, profile}

      :error ->
        {:error,
         Error.new(:unsupported_model, "Z.ai model is not supported", %{
           provider: :zai,
           model: model,
           supported: @supported_models,
           expected: "zai:glm-5.4"
         })}
    end
  end
end
