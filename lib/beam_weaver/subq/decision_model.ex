defmodule BeamWeaver.SubQ.DecisionModel do
  @moduledoc """
  SubQ Snap decisions over text, JSON state and optional inline images.
  Snap uses the System One answer format. Its decoded answers use the same
  typed response structs as `BeamWeaver.TypeSafe.DecisionModel`.
  """

  use BeamWeaver.Provider.RedactedInspect
  @behaviour BeamWeaver.Core.DecisionModel

  alias BeamWeaver.Core.{DecisionModel, Error}
  alias BeamWeaver.Core.DecisionModel.State
  alias BeamWeaver.Models.UsageCost
  alias BeamWeaver.Provider.{OpenAICompatibleClient, SystemOne, Validation}
  alias BeamWeaver.SubQ.Provider

  defstruct model: Provider.default_model(:decision),
            profile: nil,
            api_key: nil,
            endpoint: "https://api.subq.ai/v1/systemone",
            default_headers: [],
            transport: nil,
            transport_opts: [],
            timeout: 15_000

  @type t :: %__MODULE__{}

  def new(opts \\ []) do
    struct!(__MODULE__, BeamWeaver.SubQ.model_options(opts, :decision, "systemone"))
  end

  @impl true
  def decision_model?(_model), do: true
  def model_id(model), do: model.model
  def profile(model), do: model.profile

  @impl true
  def choice_question(_model, instructions, options),
    do: question(%{"type" => "choice", "instructions" => instructions, "criteria" => options})

  @impl true
  def yes_no_question(_model, instructions), do: question(%{"type" => "noul", "instructions" => instructions})

  @impl true
  def evaluate(model, input, opts) do
    id = Keyword.get(opts, :model, model.model)

    with :ok <- DecisionModel.check_options(opts, [:model, :max_bytes, :max_depth, :max_items, :store], "SubQ Snap"),
         :ok <- validate_store(opts[:store]),
         :ok <- Provider.check_model(id, :decision),
         {:ok, _bounds} <- Validation.measure(input, opts),
         {:ok, data} <- State.json(input, preserve_message_shape: true),
         :ok <- validate_input(data) do
      # `store: false` keeps the request's inputs and outputs out of SubQ's storage.
      body = data |> Map.put("model", id) |> BeamWeaver.MapShape.put_optional("store", opts[:store])
      DecisionModel.traced("subq", "SubQ.#{id}", body, opts, fn -> evaluate_body(model, body, opts) end)
    end
  end

  defp evaluate_body(model, body, opts) do
    started = System.monotonic_time(:millisecond)
    http = OpenAICompatibleClient.http(:subq, model, model.endpoint, opts, [])

    with {:ok, reply} <- SystemOne.evaluate(http, body, opts, "x-request-id") do
      cost = cost(model.profile, reply.usage, body["images"] not in [nil, []])

      {:ok,
       %{reply | latency_ms: System.monotonic_time(:millisecond) - started, metadata: %{provider: :subq, cost: cost}}}
    end
  end

  defp validate_store(store) when is_nil(store) or is_boolean(store), do: :ok
  defp validate_store(_store), do: invalid("Snap store must be true or false")

  # Snap counts image tokens inside the input tokens and reports them
  # separately when it can; without that count a request with images has no
  # estimate.
  defp cost(profile, usage, images?) do
    if not images? or is_integer(get_in(usage, [:input_token_details, :image])),
      do: UsageCost.calculate(profile, usage, at: DateTime.utc_now())
  end

  defp validate_input(%{"state" => state, "questions" => questions} = input)
       when (is_map(state) or is_list(state) or is_binary(state)) and is_map(questions) and
              map_size(questions) in 1..256 do
    cond do
      Map.keys(input) -- ~w(state questions images) != [] ->
        invalid("unexpected Snap input fields")

      not Enum.all?(questions, fn {id, q} -> String.length(id) in 1..100 and match?({:ok, _}, question(q)) end) ->
        invalid("invalid Snap question name, instructions or criteria")

      Map.has_key?(input, "images") and not valid_images?(input["images"]) ->
        invalid("expected up to 16 inline Snap images")

      true ->
        :ok
    end
  end

  defp validate_input(_input), do: invalid("Snap requires state and 1 to 256 named questions")

  defp question(%{"type" => type, "instructions" => instructions} = q)
       when is_binary(instructions) or is_list(instructions) or is_map(instructions) do
    if SystemOne.valid_criteria?(type, q["criteria"], 2..2_500),
      do: {:ok, q},
      else: invalid("invalid Snap question criteria")
  end

  defp question(_), do: invalid("Snap questions require a type and instructions")

  defp valid_images?(images) when is_list(images) and length(images) <= 16 do
    Enum.all?(images, fn
      %{"mediaType" => mime, "base64" => data} when mime in ~w(image/png image/jpeg image/webp) ->
        is_binary(data) and data != ""

      _ ->
        false
    end)
  end

  defp valid_images?(_images), do: false

  defp invalid(message), do: {:error, Error.new(:invalid_decision_input, message, %{provider: :subq})}
end
