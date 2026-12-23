defmodule BeamWeaver.Anthropic.CyberLiveTest do
  use ExUnit.Case, async: false
  @moduletag :anthropic_cyber_live

  alias BeamWeaver.Core.{ChatModel, Message}
  alias BeamWeaver.Models
  alias BeamWeaver.TestSupport.ConfigHelper

  setup_all do
    ConfigHelper.put_config(:anthropic, api_key: System.fetch_env!("ANTHROPIC_API_KEY"))
  end

  for id <- ~w(claude-mythos-5-2 claude-mythos-5-1 claude-opus-5-6 claude-opus-5-5 claude-sonnet-5-6 claude-sonnet-5-5) do
    test "#{id} returns a text response using the configured Anthropic key" do
      id = unquote(id)
      model = Models.init_chat_model!("anthropic:" <> id, max_tokens: 256, timeout: 45_000)
      assert model.profile.extra.access_program == :cyber_verification
      assert {:ok, reply} = ChatModel.invoke(model, "Reply with just the word OK.")
      assert String.trim(Message.text(reply)) == "OK"
      assert reply.response_metadata.model.model == id
      assert is_binary(reply.response_metadata.request_id)
      assert reply.usage_metadata.total_tokens > 0
      raw_usage = reply.response_metadata.raw_provider_response["usage"]
      cost = Models.UsageCost.calculate(model.profile, reply.usage_metadata)
      assert cost.total_cost > 0
      assert Models.UsageCost.calculate(model.profile, raw_usage) == cost
    end
  end
end
