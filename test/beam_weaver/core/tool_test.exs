defmodule BeamWeaver.Core.ToolTest do
  use ExUnit.Case, async: true

  alias BeamWeaver.Core.Error
  alias BeamWeaver.Core.Message
  alias BeamWeaver.Core.Tool
  alias BeamWeaver.Core.ToolResult

  defmodule RefusingTool do
    use BeamWeaver.Tool

    name "refuse"
    description "Refuses or answers with a bare value."

    schema do
      field :answer, :string
    end

    @impl true
    def invoke(_tool, %{"answer" => "no"}, _opts), do: {:error, "not allowed"}
    def invoke(_tool, %{"answer" => answer}, _opts), do: answer
  end

  defmodule GetInvoice do
    use BeamWeaver.Tool

    name "get_invoice"
    description "Get the invoice of an order."
    response_format :content_and_artifact

    schema do
      field :order_id, :string
    end

    @impl true
    def invoke(_tool, %{"order_id" => id}, _opts),
      do: {:ok, {"Invoice for #{id}: $49.00, paid.", %{pdf_url: "https://acme.example/invoices/#{id}.pdf"}}}
  end

  defmodule SetPriority do
    use BeamWeaver.Tool

    alias BeamWeaver.Graph.Command

    name "set_priority"
    description "Set the priority of the current ticket."
    response_format :content_and_artifact
    injected :tool_call_id, :tool_call_id

    schema do
      field :priority, :string
    end

    @impl true
    def invoke(_tool, %{"priority" => priority, tool_call_id: id}, _opts) do
      message = Message.tool("Priority set to #{priority}.", tool_call_id: id)
      {:ok, %Command{update: %{priority: priority, messages: [message]}}}
    end
  end

  defmodule UndescribedTool do
    @moduledoc """
    Look up the shipping status of an order.
    """

    use BeamWeaver.Tool

    schema do
      field :order_id, :string
    end

    @impl true
    def invoke(_tool, _args, _opts), do: {:ok, "shipped"}
  end

  defmodule DescribedTool do
    @moduledoc "Not sent to the model."

    use BeamWeaver.Tool

    description "Sent to the model."

    @impl true
    def invoke(_tool, _args, _opts), do: {:ok, "ok"}
  end

  defmodule HiddenDocTool do
    @moduledoc false

    use BeamWeaver.Tool

    @impl true
    def invoke(_tool, _args, _opts), do: {:ok, "ok"}
  end

  test "an agent keeps a content_and_artifact tool's artifact in the tool message metadata" do
    model =
      BeamWeaver.Models.init_chat_model!("fake:chat",
        responses: [
          BeamWeaver.Models.FakeChatModel.tool_call("get_invoice", %{"order_id" => "A-1001"}),
          "Your invoice is attached."
        ]
      )

    {:ok, agent} = BeamWeaver.Agent.build(model: model, tools: [GetInvoice])
    assert {:ok, %{messages: messages}} = BeamWeaver.Agent.invoke(agent, %{messages: ["Invoice for A-1001?"]})

    assert %Message{content: "Invoice for A-1001: $49.00, paid.", metadata: metadata} =
             Enum.find(messages, &(&1.role == :tool))

    assert metadata.artifact == %{pdf_url: "https://acme.example/invoices/A-1001.pdf"}
    assert metadata.status == "success"
  end

  test "a content_and_artifact tool's command, tool message or list of them passes through as it is" do
    model =
      BeamWeaver.Models.init_chat_model!("fake:chat",
        responses: [BeamWeaver.Models.FakeChatModel.tool_call("set_priority", %{"priority" => "urgent"}), "Done."]
      )

    {:ok, agent} = BeamWeaver.Agent.build(model: model, tools: [SetPriority])
    assert {:ok, result} = BeamWeaver.Agent.invoke(agent, %{messages: ["My package arrived broken!"]})

    assert result.priority == "urgent"
    assert %Message{content: "Priority set to urgent."} = Enum.find(result.messages, &(&1.role == :tool))

    returning = fn output ->
      Tool.from_function!(
        name: "lookup",
        description: "Looks something up.",
        input_schema: %{type: "object", properties: %{}},
        response_format: :content_and_artifact,
        handler: fn _input, _opts -> output end
      )
    end

    message = Message.tool("found", tool_call_id: "call-1")
    command = %BeamWeaver.Graph.Command{update: %{messages: [message]}}

    for output <- [command, message, [command], [message, command]] do
      assert {:ok, ^output} = Tool.invoke(returning.(output), %{})
    end

    assert {:ok, %ToolResult{content: "found", artifact: %{id: 1}}} =
             Tool.invoke(returning.({:content_and_artifact, "found", %{id: 1}}), %{})
  end

  test "a tool without a description is described by its moduledoc" do
    assert Tool.description(UndescribedTool) == "Look up the shipping status of an order."
    assert Tool.tool_call_schema(UndescribedTool)["description"] == "Look up the shipping status of an order."
    assert Tool.description(DescribedTool) == "Sent to the model."
    assert Tool.description(HiddenDocTool) == ""
  end

  test "module tools may return an error reason or a bare value" do
    assert {:error, %Error{type: :tool_error, message: "not allowed"}} =
             Tool.invoke(RefusingTool, %{"answer" => "no"})

    assert {:ok, "yes"} = Tool.invoke(RefusingTool, %{"answer" => "yes"})
  end

  test "validates required input before invoking a tool handler" do
    tool =
      Tool.from_function!(
        name: "adder",
        description: "Adds two numbers",
        input_schema: %{required: [:a, :b]},
        handler: fn input, _opts -> input.a + input.b end
      )

    assert {:error, error} = Tool.invoke(tool, %{a: 1})
    assert error.type == :invalid_input
    assert error.details.missing == [:b]
  end

  test "normalizes closed tool input and enforces declared bounds" do
    schema = %{
      "type" => "object",
      "properties" => %{
        "name" => %{"type" => "string", "minLength" => 2, "maxLength" => 4},
        "count" => %{"type" => "integer", "minimum" => 1, "maximum" => 3},
        "tags" => %{
          "type" => "array",
          "items" => %{"type" => "string", "maxLength" => 3},
          "maxItems" => 2
        }
      },
      "required" => ["name"],
      "additionalProperties" => false
    }

    assert {:ok, %{"name" => "okay", "count" => 2, "tags" => ["one"]}} =
             Tool.normalize_input(schema, %{name: "okay", count: 2, tags: ["one"]})

    for input <- [
          %{"name" => "same", name: "okay"},
          %{"name" => "x"},
          %{"name" => "okay", "count" => 4},
          %{"name" => "okay", "tags" => ["one", "two", "three"]},
          %{"name" => "okay", "unknown" => true}
        ] do
      assert {:error, %Error{type: :invalid_input}} = Tool.normalize_input(schema, input)
    end
  end

  test "an array or object argument sent as a JSON string is decoded for validation and for the tool" do
    schema = %{
      "type" => "object",
      "properties" => %{
        "ids" => %{"type" => "array", "items" => %{"type" => "integer", "minimum" => 1}},
        "filters" => %{
          "type" => ["object", "null"],
          "properties" => %{"tags" => %{"type" => "array", "items" => %{"type" => "string"}}},
          "additionalProperties" => false
        },
        "note" => %{"type" => "string"},
        "payload" => %{"type" => ["string", "array"]}
      },
      "required" => ["ids"]
    }

    input = %{
      "ids" => " [1, 2]",
      "filters" => ~S({"tags": "[\"new\"]"}),
      "note" => "[1, 2]",
      "payload" => "[1, 2]"
    }

    expected = %{"ids" => [1, 2], "filters" => %{"tags" => ["new"]}, "note" => "[1, 2]", "payload" => "[1, 2]"}
    assert {:ok, ^expected} = Tool.normalize_input(schema, input)
    assert :ok = Tool.validate_input(schema, input)

    tool =
      Tool.from_function!(
        name: "echo",
        description: "Echoes.",
        input_schema: schema,
        handler: fn args, _opts -> {:ok, args} end
      )

    assert {:ok, ^expected} = Tool.invoke(tool, input)
    assert {:ok, %{ids: [3]}} = Tool.invoke(tool, %{ids: "[3]"})

    # A string that is not the expected JSON is still reported.
    for bad <- [
          %{"ids" => "1, 2"},
          %{"ids" => "{}"},
          %{"ids" => "[0]"},
          %{"ids" => "[1"},
          %{"filters" => "[]", "ids" => [1]}
        ] do
      assert {:error, %Error{type: :invalid_input}} = Tool.invoke(tool, bad)
    end
  end

  test "a nullable object or array property accepts nil and validates any other value" do
    schema = %{
      "type" => "object",
      "properties" => %{
        "filters" => %{
          "type" => ["object", "null"],
          "properties" => %{"status" => %{"type" => "string", "enum" => ["open", "shipped"]}},
          "required" => ["status"],
          "additionalProperties" => false
        },
        "ids" => %{"type" => ["array", "null"], "items" => %{"type" => "integer", "minimum" => 1}}
      }
    }

    assert {:ok, %{"filters" => nil, "ids" => nil}} = Tool.normalize_input(schema, %{filters: nil, ids: nil})

    assert {:ok, %{"filters" => %{"status" => "open"}, "ids" => [1, 2]}} =
             Tool.normalize_input(schema, %{filters: %{status: "open"}, ids: [1, 2]})

    for input <- [
          %{"filters" => %{"status" => "lost"}},
          %{"filters" => %{}},
          %{"filters" => %{"status" => "open", "region" => "eu"}},
          %{"ids" => [1, 0]}
        ] do
      assert {:error, %Error{type: :invalid_input}} = Tool.normalize_input(schema, input)
    end
  end

  test "applies schema defaults before validating required input" do
    tool =
      Tool.from_function!(
        name: "defaulted_limit",
        description: "Uses a schema default",
        input_schema: %{
          type: "object",
          properties: %{limit: %{type: "integer", default: 3}},
          required: [:limit]
        },
        handler: fn input, _opts -> input.limit end
      )

    assert {:ok, 3} = Tool.invoke(tool, %{})
  end

  test "normalizes handler errors to tagged core errors" do
    tool =
      Tool.from_function!(
        name: "exploder",
        description: "Raises",
        input_schema: %{required: []},
        handler: fn _input, _opts -> raise "boom" end
      )

    assert {:error, error} = Tool.invoke(tool, %{})
    assert error.type == :tool_exception
    assert error.message =~ "boom"
  end

  test "tool error handling policies can return native content or error tool messages" do
    bool_handler =
      Tool.from_function!(
        name: "bool_exploder",
        description: "Raises",
        input_schema: %{type: "object", required: []},
        handle_tool_error: true,
        handler: fn _input, _opts -> raise "boom" end
      )

    assert {:ok, "boom"} = Tool.invoke(bool_handler, %{})

    string_handler =
      Tool.from_function!(
        name: "string_exploder",
        description: "Raises",
        input_schema: %{type: "object", required: []},
        handle_tool_error: "handled",
        handler: fn _input, _opts -> raise "boom" end
      )

    assert {:ok, "handled"} = Tool.invoke(string_handler, %{})

    callable_handler =
      Tool.from_function!(
        name: "callable_exploder",
        description: "Raises",
        input_schema: %{type: "object", required: []},
        handle_tool_error: fn error -> "callable:#{error.type}:#{error.message}" end,
        handler: fn _input, _opts -> raise "boom" end
      )

    assert {:ok, "callable:tool_exception:boom"} = Tool.invoke(callable_handler, %{})

    unhandled =
      Tool.from_function!(
        name: "unhandled_exploder",
        description: "Raises",
        input_schema: %{type: "object", required: []},
        handle_tool_error: false,
        handler: fn _input, _opts -> raise "boom" end
      )

    assert {:error, %Error{type: :tool_exception}} = Tool.invoke(unhandled, %{})

    assert {:ok, %Message{role: :tool, content: "handled", status: :error, tool_call_id: "call-err"}} =
             Tool.invoke(string_handler, %{
               type: "tool_call",
               name: "string_exploder",
               id: "call-err",
               args: %{}
             })
  end

  test "validation error handling policies format invalid input without executing handlers" do
    parent = self()

    validation_tool =
      Tool.from_function!(
        name: "needs_value",
        description: "Requires a value",
        input_schema: %{
          type: "object",
          properties: %{value: %{type: "string"}},
          required: [:value]
        },
        handle_validation_error: fn error ->
          "validation:#{Enum.join(error.details.missing, ",")}"
        end,
        handler: fn _input, _opts ->
          send(parent, :executed)
          "should not run"
        end
      )

    assert {:ok, "validation:value"} = Tool.invoke(validation_tool, %{})
    refute_received :executed

    bool_tool =
      %{validation_tool | handle_validation_error: true}

    assert {:ok, message} =
             Tool.invoke(bool_tool, %{
               "type" => "tool_call",
               "name" => "needs_value",
               "id" => "call-validation",
               "args" => %{}
             })

    assert %Message{
             role: :tool,
             content: "tool input is missing required keys",
             status: :error,
             tool_call_id: "call-validation"
           } = message

    string_tool = %{validation_tool | handle_validation_error: "bad input"}
    assert {:ok, "bad input"} = Tool.invoke(string_tool, %{})

    unhandled = %{validation_tool | handle_validation_error: false}
    assert {:error, %Error{type: :invalid_input}} = Tool.invoke(unhandled, %{})

    raising_tool =
      %{
        validation_tool
        | handle_validation_error: true,
          handler: fn _input, _opts -> raise "not validation" end
      }

    assert {:error, %Error{type: :tool_exception, message: "not validation"}} =
             Tool.invoke(raising_tool, %{value: "ok"})
  end

  test "parse_args can coerce model arguments before schema validation" do
    tool =
      Tool.from_function!(
        name: "coerce_count",
        description: "Coerce count",
        input_schema: %{
          type: "object",
          properties: %{count: %{type: "integer"}},
          required: [:count]
        },
        parse_args: fn %{"count" => count} when is_binary(count) ->
          {:ok, %{"count" => String.to_integer(count)}}
        end,
        handler: fn %{"count" => count}, _opts -> count * 2 end
      )

    assert {:ok, 6} = Tool.invoke(tool, %{"count" => "3"})
  end

  test "parse_args :ok keeps arguments unchanged" do
    tool =
      Tool.from_function!(
        name: "passthrough",
        description: "Pass through",
        input_schema: %{type: "object", properties: %{value: %{type: "string"}}},
        parse_args: fn _args -> :ok end,
        handler: fn %{"value" => value}, _opts -> value end
      )

    assert {:ok, "ok"} = Tool.invoke(tool, %{"value" => "ok"})
  end

  test "parse_args failures use validation error handling policy" do
    parent = self()

    tool =
      Tool.from_function!(
        name: "parser_error",
        description: "Parser error",
        input_schema: %{type: "object"},
        parse_args: fn _args -> {:error, :bad_args} end,
        handle_validation_error: fn error -> "parse failed:#{error.details.reason}" end,
        handler: fn _args, _opts ->
          send(parent, :executed)
          "ran"
        end
      )

    assert {:ok, "parse failed::bad_args"} = Tool.invoke(tool, %{})
    refute_received :executed
  end

  test "parse_args exceptions and invalid return shapes become invalid input errors" do
    raising =
      Tool.from_function!(
        name: "raising_parser",
        description: "Raises in parser",
        input_schema: %{type: "object"},
        parse_args: fn _args -> raise "bad parse" end,
        handler: fn _args, _opts -> "ran" end
      )

    invalid =
      Tool.from_function!(
        name: "invalid_parser",
        description: "Invalid parser return",
        input_schema: %{type: "object"},
        parse_args: fn _args -> {:ok, "not a map"} end,
        handler: fn _args, _opts -> "ran" end
      )

    assert {:error, %Error{type: :invalid_input, message: "tool parse_args raised an exception"}} =
             Tool.invoke(raising, %{})

    assert {:error, %Error{type: :invalid_input, message: "tool parse_args returned a non-map"}} =
             Tool.invoke(invalid, %{})
  end

  test "hides runtime-injected arguments from public schemas and validation" do
    tool =
      Tool.from_function!(
        name: "search",
        description: "Searches with runtime context",
        input_schema: %{
          type: "object",
          properties: %{
            query: %{type: "string"},
            state: %{type: "object"},
            tool_runtime: %{type: "object"},
            tool_call_id: %{type: "string"}
          },
          required: [:query, :state, :tool_runtime, :tool_call_id]
        },
        injected: [state: :state, tool_runtime: :tool_runtime, tool_call_id: :tool_call_id],
        handler: fn input, _opts ->
          "#{input.query}:#{input.state.user}:#{input.tool_call_id}"
        end
      )

    assert Tool.raw_input_schema(tool).properties |> Map.keys() |> Enum.sort() ==
             [:query, :state, :tool_call_id, :tool_runtime]

    assert Tool.input_schema(tool) == %{
             type: "object",
             properties: %{query: %{type: "string"}},
             required: [:query]
           }

    assert :ok = Tool.validate_input(Tool.input_schema(tool), %{query: "cats"})

    assert {:ok, "cats:ada:call-1"} =
             Tool.invoke(tool, %{query: "cats", state: %{user: "ada"}, tool_call_id: "call-1"})
  end

  test "exposes args, single-input, invoke, and tool-call schema helpers" do
    tool =
      Tool.from_function!(
        name: "lookup",
        description: "Looks up an item",
        input_schema: %{
          "type" => "object",
          "properties" => %{
            "query" => %{"type" => "string"},
            "tool_runtime" => %{"type" => "object"}
          },
          "required" => ["query", "tool_runtime"]
        },
        injected: %{"tool_runtime" => :tool_runtime},
        handler: fn input, opts ->
          {:ok, {input["query"], Keyword.get(opts, :tenant)}}
        end
      )

    assert Tool.args(tool) == %{"query" => %{"type" => "string"}}
    assert Tool.single_input?(tool)

    assert Tool.tool_call_schema(tool) == %{
             "name" => "lookup",
             "description" => "Looks up an item",
             "parameters" => %{
               "type" => "object",
               "properties" => %{"query" => %{"type" => "string"}},
               "required" => ["query"]
             }
           }

    assert {:ok, {"beam", "acme"}} = Tool.invoke(tool, %{"query" => "beam"}, tenant: "acme")
    assert {:ok, {"async", "acme"}} = Tool.invoke(tool, %{"query" => "async"}, tenant: "acme")
  end

  test "single-input tools accept scalar values" do
    tool =
      Tool.from_function!(
        name: "echo",
        description: "Echoes one value",
        input_schema: %{
          type: "object",
          properties: %{query: %{type: "string"}},
          required: [:query]
        },
        handler: fn input, _opts -> input.query end
      )

    assert Tool.single_input?(tool)
    assert {:ok, "beam"} = Tool.invoke(tool, "beam")
  end

  test "tool_call inputs validate args, inject call id, and wrap output as tool messages" do
    tool =
      Tool.from_function!(
        name: "structured_api",
        description: "Structured API",
        input_schema: %{
          type: "object",
          properties: %{
            arg1: %{type: "integer"},
            arg2: %{type: "boolean"},
            arg3: %{type: ["object", "null"], default: nil},
            tool_call_id: %{type: "string"}
          },
          required: [:arg1, :arg2, :tool_call_id]
        },
        injected: [tool_call_id: :tool_call_id],
        handler: fn input, _opts ->
          "#{input.arg1} #{input.arg2} #{inspect(input.arg3)} #{input.tool_call_id}"
        end
      )

    tool_call = %{
      type: "tool_call",
      name: "structured_api",
      id: "123",
      args: %{arg1: 1, arg2: true}
    }

    assert {:ok,
            %Message{
              role: :tool,
              content: "1 true nil 123",
              tool_call_id: "123",
              name: "structured_api",
              status: :success
            }} = Tool.invoke(tool, tool_call)

    invalid_call = %{tool_call | args: %{arg1: 1}} |> Map.delete(:type)
    assert {:error, error} = Tool.invoke(tool, invalid_call)
    assert error.type == :invalid_input
  end

  test "tool_call invocation preserves provider call IDs and does not mutate inputs" do
    tool =
      Tool.from_function!(
        name: "echo",
        description: "Echoes a value",
        input_schema: %{
          type: "object",
          properties: %{value: %{type: "integer"}, tool_call_id: %{type: "string"}},
          required: [:value, :tool_call_id]
        },
        injected: [tool_call_id: :tool_call_id],
        handler: fn input, _opts -> "#{input.value}:#{input.tool_call_id}" end
      )

    tool_call = %{type: "tool_call", name: "echo", id: "", args: %{value: 42}}

    assert {:ok, %Message{content: "42:", tool_call_id: ""}} = Tool.invoke(tool, tool_call)
    assert tool_call == %{type: "tool_call", name: "echo", id: "", args: %{value: 42}}

    call_with_id = %{type: "tool_call", name: "echo", id: "async-id", args: %{value: 7}}

    assert {:ok, %Message{content: "7:async-id", tool_call_id: "async-id"}} = Tool.invoke(tool, call_with_id)
    assert call_with_id == %{type: "tool_call", name: "echo", id: "async-id", args: %{value: 7}}
  end

  test "content_and_artifact tools return a ToolResult, or a tool message for a tool call" do
    tool =
      Tool.from_function!(
        name: "artifact_tool",
        description: "Returns content and artifact",
        input_schema: %{
          type: "object",
          properties: %{value: %{type: "string"}},
          required: [:value]
        },
        response_format: :content_and_artifact,
        handler: fn input, _opts ->
          value = input[:value] || input["value"]
          {String.upcase(value), %{raw: value}}
        end
      )

    assert {:ok, %ToolResult{content: "BEAM", artifact: %{raw: "beam"}, status: :success}} =
             Tool.invoke(tool, %{value: "beam"})

    assert {:ok, %Message{content: "BEAM", artifacts: [%{raw: "beam"}], tool_call_id: "call-1"}} =
             Tool.invoke(tool, %{
               "type" => "tool_call",
               "name" => "artifact_tool",
               "id" => "call-1",
               "args" => %{"value" => "beam"}
             })
  end

  test "format_output preserves structured tool outputs and wraps non-message content" do
    messages = [
      Message.tool("a", tool_call_id: "1", name: "t"),
      Message.tool("b", tool_call_id: "2", name: "t")
    ]

    assert Tool.format_output(messages, tool_call_id: "0", name: "t") == messages

    assert %Message{content: wrapped_content, tool_call_id: "0"} =
             Tool.format_output([hd(messages), "oops"], tool_call_id: "0", name: "t")

    assert wrapped_content =~ "oops"

    assert %Message{content: "[]", tool_call_id: "0"} =
             Tool.format_output([], tool_call_id: "0", name: "t")

    assert %Message{content: [%{type: :text, text: "ok"}], tool_call_id: "0"} =
             Tool.format_output([%{"type" => "text", "text" => "ok"}],
               tool_call_id: "0",
               name: "t"
             )

    result = ToolResult.success("done", artifact: %{trace: 1})
    assert Tool.format_output(result, tool_call_id: "0", name: "t") == result
  end

  test "tool_call invocation preserves lists of structured tool messages" do
    tool =
      Tool.from_function!(
        name: "multi",
        description: "Returns multiple tool messages",
        input_schema: %{
          type: "object",
          properties: %{count: %{type: "integer"}},
          required: [:count]
        },
        handler: fn input, _opts ->
          Enum.map(
            1..input.count,
            &Message.tool("result-#{&1}", tool_call_id: "sub-#{&1}", name: "multi")
          )
        end
      )

    assert {:ok, results} =
             Tool.invoke(tool, %{type: "tool_call", name: "multi", id: "outer", args: %{count: 3}})

    assert Enum.map(results, & &1.tool_call_id) == ["sub-1", "sub-2", "sub-3"]
  end

  test "stores explicit return_direct metadata on function tools" do
    direct =
      Tool.from_function!(
        name: "finish",
        description: "Finishes the agent loop",
        input_schema: %{},
        return_direct: true,
        handler: fn _input, _opts -> "done" end
      )

    normal =
      Tool.from_function!(
        name: "continue",
        description: "Continues the agent loop",
        input_schema: %{},
        handler: fn _input, _opts -> "ok" end
      )

    assert Tool.return_direct(direct)
    refute Tool.return_direct(normal)
  end

  test "a null-typed input property accepts only nil" do
    tool =
      Tool.from_function!(
        name: "nothing",
        description: "Takes nothing",
        input_schema: %{properties: %{none: %{type: "null"}}},
        handler: fn input, _opts -> input end
      )

    assert {:error, %{details: %{key: :none, expected: "null"}}} = Tool.invoke(tool, %{none: "x"})
    assert {:ok, %{none: nil}} = Tool.invoke(tool, %{none: nil})
  end

  test "rejects invalid schema property types before invoking the handler" do
    parent = self()

    tool =
      Tool.from_function!(
        name: "select_number",
        description: "Selects a number",
        input_schema: %{
          properties: %{value: %{type: "integer"}, label: %{type: ["string", "null"]}},
          required: [:value]
        },
        handler: fn input, _opts ->
          send(parent, {:executed, input})
          input
        end
      )

    assert {:error, error} = Tool.invoke(tool, %{value: "37", label: nil})
    assert error.type == :invalid_input
    assert error.message == "tool input has invalid type"
    assert error.details.key == :value
    assert error.details.expected == "integer"

    refute_receive {:executed, _input}

    assert {:ok, %{value: 37, label: nil}} = Tool.invoke(tool, %{value: 37, label: nil})
    assert_receive {:executed, %{value: 37, label: nil}}
  end
end
