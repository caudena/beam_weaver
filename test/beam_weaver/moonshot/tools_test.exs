defmodule BeamWeaver.Moonshot.ToolsTest do
  use ExUnit.Case, async: true

  alias BeamWeaver.Moonshot.Tools

  defp function_tool(name) do
    %{"type" => "function", "function" => %{"name" => name, "parameters" => %{"type" => "object"}}}
  end

  test "accepts names of up to 128 characters that start with a letter or underscore" do
    for name <- ["a", "_private", "get_weather", "get-weather-2", String.duplicate("a", 128)] do
      assert :ok = Tools.validate_chat_tools([function_tool(name)]),
             "expected #{inspect(name)} to be a valid Moonshot function tool name"
    end
  end

  test "rejects empty, over-long, digit- or hyphen-leading and invalid-character names" do
    for name <- ["", String.duplicate("a", 129), "7tool", "-x", "has space", "bad/name"] do
      assert {:error, error} = Tools.validate_chat_tools([function_tool(name)]),
             "expected #{inspect(name)} to be rejected"

      assert error.details.pattern == "^[a-zA-Z_][a-zA-Z0-9_-]{0,127}$"
    end
  end
end
