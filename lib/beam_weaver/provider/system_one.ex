defmodule BeamWeaver.Provider.SystemOne do
  @moduledoc false

  alias BeamWeaver.Core.Error
  alias BeamWeaver.Provider.{HTTPClient, ResponseDecoder, Validation}
  alias BeamWeaver.Result
  alias BeamWeaver.TypeSafe.{BoxAnswer, ChoiceAnswer, NoulAnswer, Response, ScoreAnswer}

  # Provider distributions are rounded; do not require exact floating-point equality.
  @rounding_tolerance 0.02

  # Jev and Snap use the same decisions protocol and typed answers. Each
  # provider supplies its own HTTP client, request ID header and input limits.
  def evaluate(http, body, opts, request_id_header) do
    with {:ok, raw, request_id} <- json(HTTPClient.post_json(http, body, opts), http.provider, request_id_header) do
      decode(raw, body["questions"], body["model"], request_id, opts)
    end
  end

  def json(result, provider, request_id_header) do
    with {:ok, raw} <-
           ResponseDecoder.json(result,
             provider: provider,
             provider_name: HTTPClient.provider_label(provider),
             request_id_header: request_id_header,
             error_payload: &detail/1
           ),
         {:ok, response} <- result do
      {:ok, raw, ResponseDecoder.response_header(response, request_id_header)}
    end
  end

  defp detail(%{"detail" => %{} = error}), do: Map.put_new(error, "type", error["error_type"])
  defp detail(%{"detail" => message}) when is_binary(message), do: %{"message" => message}
  defp detail(_), do: nil

  def entry?(value), do: is_nil(value) or is_binary(value) or is_map(value) or is_list(value)

  def valid_criteria?("choice", criteria, count) when is_map(criteria),
    do: map_size(criteria) in count and Enum.all?(criteria, fn {key, value} -> key != "" and entry?(value) end)

  def valid_criteria?("score", criteria, _) when is_list(criteria),
    do: length(criteria) in 2..10 and Enum.all?(criteria, &(not is_nil(&1) and entry?(&1)))

  def valid_criteria?("noul", nil, _), do: true

  def valid_criteria?("noul", criteria, _) when is_map(criteria),
    do: Enum.all?(criteria, fn {key, value} -> key in ["true", "false"] and entry?(value) end)

  def valid_criteria?(_, _, _), do: false

  def decode(body, questions, requested_model, request_id, opts \\ []) do
    with {:ok, _bounds} <- Validation.measure(body, opts),
         %{"model" => model, "answers" => answers, "usage" => usage} <- body,
         true <- is_binary(model) and model != "" and is_map(answers),
         true <- is_map(questions) and map_size(answers) == map_size(questions),
         {:ok, decoded} <-
           Result.traverse(questions, fn {id, question} ->
             with {:ok, answer} <- answer(Map.get(answers, id), question), do: {:ok, {id, answer}}
           end),
         {:ok, usage} <- usage(usage) do
      {:ok,
       %Response{
         model: model,
         requested_model: requested_model,
         request_id: request_id,
         answers: Map.new(decoded),
         usage: usage
       }}
    else
      {:error, error} -> {:error, error}
      _ -> invalid()
    end
  end

  defp answer(%{"type" => "noul", "noul" => value}, %{"type" => "noul"})
       when is_number(value) and value >= 0 and value <= 1,
       do: {:ok, %NoulAnswer{noul: value}}

  defp answer(
         %{"type" => "choice", "choice" => choice, "confidence" => confidence, "probabilities" => probabilities},
         %{"type" => "choice", "criteria" => criteria}
       ) do
    with true <- probability?(confidence) and is_map(probabilities),
         {:ok, winner} <- Map.fetch(probabilities, choice),
         true <- probability?(winner) and distribution?(probabilities, criteria, winner) do
      {:ok, %ChoiceAnswer{choice: choice, confidence: confidence, probabilities: probabilities}}
    else
      _ -> invalid()
    end
  end

  defp answer(
         %{
           "type" => "score",
           "score" => score,
           "confidence" => confidence,
           "probabilities" => probabilities,
           "legend" => legend
         },
         %{"type" => "score", "criteria" => criteria}
       ) do
    expected_legend = criteria |> Enum.with_index() |> Map.new(fn {v, i} -> {to_string(i), v} end)

    if probability?(confidence) and is_number(score) and score >= 0 and score <= map_size(expected_legend) - 1 and
         legend == expected_legend and distribution?(probabilities, expected_legend, 1) do
      {:ok, %ScoreAnswer{score: score, confidence: confidence, probabilities: probabilities, legend: legend}}
    else
      invalid()
    end
  end

  defp answer(
         %{
           "type" => "box",
           "box" => %{"top" => top, "bottom" => bottom, "left" => left, "right" => right},
           "confidence" => confidence
         },
         %{"type" => "box"}
       ) do
    if Enum.all?([top, bottom, left, right], &probability?/1) and
         top <= bottom and left <= right and (is_nil(confidence) or probability?(confidence)) do
      {:ok, %BoxAnswer{box: %{top: top, bottom: bottom, left: left, right: right}, confidence: confidence}}
    else
      invalid()
    end
  end

  defp answer(_, _), do: invalid()

  defp usage(%{"input_tokens" => input, "output_tokens" => output} = usage)
       when is_integer(input) and input >= 0 and is_integer(output) and output >= 0 do
    counts = %{input_tokens: input, output_tokens: output, total_tokens: input + output}

    # Image tokens, when the provider reports how many of the input tokens they were.
    case get_in(usage, ["input_tokens_details", "multimodal_tokens", "image"]) do
      image when is_integer(image) and image >= 0 -> {:ok, Map.put(counts, :input_token_details, %{image: image})}
      _absent -> {:ok, counts}
    end
  end

  defp usage(_), do: invalid()

  defp probability?(v), do: is_number(v) and v >= 0 and v <= 1

  # Equal sizes and one successful lookup per key establish exact coverage.
  # For choice answers, no option may exceed the reported winner (ties are valid).
  defp distribution?(values, expected, ceiling) when is_map(values) and map_size(values) == map_size(expected) do
    sum =
      Enum.reduce_while(values, 0, fn {key, value}, total ->
        if Map.has_key?(expected, key) and probability?(value) and value <= ceiling,
          do: {:cont, total + value},
          else: {:halt, :invalid}
      end)

    is_number(sum) and abs(sum - 1) <= @rounding_tolerance
  end

  defp distribution?(_, _, _), do: false
  defp invalid, do: {:error, Error.new(:invalid_provider_response, "invalid System One decision response")}
end
