defmodule BeamWeaver.TypeSafe.Decoder do
  @moduledoc false

  defdelegate decode(body, questions, requested_model, request_id, opts \\ []),
    to: BeamWeaver.Provider.SystemOne
end
