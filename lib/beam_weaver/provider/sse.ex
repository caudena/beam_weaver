defmodule BeamWeaver.Provider.SSE do
  @moduledoc false

  @spec events(binary() | term()) :: [map()]
  def events(body) when is_binary(body) do
    {events, _buffer} = process_chunk("", body <> "\n\n")
    events
  end

  def events(_body), do: []

  @spec process_chunk(binary(), binary() | term(), keyword()) :: {[map()], binary()}
  def process_chunk(buffer, chunk, opts \\ []) do
    {events, remaining, _done?} = decode_chunk(buffer, chunk, opts)
    {events, remaining}
  end

  # Report the wire terminator separately. A JSON string containing "[DONE]"
  # is ordinary event data and cannot complete a stream.
  @spec decode_chunk(binary(), term(), keyword()) :: {[map()], binary(), boolean()}
  def decode_chunk(buffer, chunk, opts \\ [])

  def decode_chunk(buffer, chunk, opts) when is_binary(buffer) and is_binary(chunk) do
    (buffer <> chunk)
    |> String.replace("\r\n", "\n")
    |> String.split("\n\n")
    |> decode_frames(opts, [], false)
  end

  def decode_chunk(buffer, _chunk, _opts) when is_binary(buffer), do: {[], buffer, false}

  defp decode_frames([remaining], _opts, events, done?), do: {Enum.reverse(events), remaining, done?}

  defp decode_frames([frame | rest], opts, events, done?) do
    case parse_event(frame, opts) do
      :done ->
        events = if opts[:include_done], do: [%{"data" => "[DONE]"} | events], else: events
        decode_frames(rest, opts, events, true)

      :skip ->
        decode_frames(rest, opts, events, done?)

      event ->
        decode_frames(rest, opts, [event | events], done?)
    end
  end

  defp parse_event(event, opts) do
    lines = String.split(event, "\n", trim: true)

    event_name =
      lines
      |> Enum.find_value(fn
        "event:" <> event -> String.trim(event)
        _line -> nil
      end)

    data =
      lines
      |> Enum.filter(&String.starts_with?(&1, "data:"))
      |> Enum.map(&String.trim_leading(&1, "data:"))
      |> Enum.map_join("\n", &String.trim/1)

    decode_data(data, event_name, opts)
  end

  defp decode_data("[DONE]", _event_name, _opts), do: :done
  defp decode_data("", _event_name, _opts), do: :skip

  defp decode_data(data, event_name, opts) do
    case BeamWeaver.JSON.decode(data) do
      {:ok, decoded} -> %{"event" => event_name, "data" => decoded}
      {:error, _} -> if opts[:strict], do: raise(ArgumentError, "provider SSE event contains invalid JSON"), else: :skip
    end
  end
end
