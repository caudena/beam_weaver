defmodule BeamWeaver.Provider.Multipart do
  @moduledoc false
  # Encodes a `multipart/form-data` body. Fields keep their order, which some
  # providers require (DeepSeek reads `purpose` before `file`).

  @type field :: {atom() | String.t(), term()}

  @doc """
  Returns the content type, with its boundary, and the encoded body.

  A field's value is sent as text. `{:file, data, opts}` sends `data` as a
  file part, named by `filename:` and typed by `content_type:`.
  """
  @spec encode([field()]) :: {String.t(), binary()}
  def encode(fields) when is_list(fields) do
    boundary = "beamweaver-" <> Base.encode16(:crypto.strong_rand_bytes(16), case: :lower)
    body = IO.iodata_to_binary([Enum.map(fields, &part(&1, boundary)), "--", boundary, "--\r\n"])

    {"multipart/form-data; boundary=" <> boundary, body}
  end

  defp part({name, {:file, data, opts}}, boundary) when is_binary(data) do
    [
      ["--", boundary, "\r\n"],
      ["content-disposition: form-data; name=\"", quoted(name), "\"; filename=\"", quoted(opts[:filename] || "file")],
      "\"\r\n",
      ["content-type: ", opts[:content_type] || "application/octet-stream", "\r\n\r\n"],
      data,
      "\r\n"
    ]
  end

  defp part({name, value}, boundary) do
    [
      "--",
      boundary,
      "\r\ncontent-disposition: form-data; name=\"",
      quoted(name),
      "\"\r\n\r\n",
      to_string(value),
      "\r\n"
    ]
  end

  # A quote or line break in a name would end the header early.
  defp quoted(value) do
    value
    |> to_string()
    |> String.replace(["\"", "\r", "\n"], fn
      "\"" -> "%22"
      "\r" -> "%0D"
      "\n" -> "%0A"
    end)
  end
end
