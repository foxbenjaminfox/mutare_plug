defmodule Mutare.Plug.Status do
  @moduledoc """
  `:http_status` — swaps a literal status in `Plug.Conn.put_status/2`, `send_resp/3`,
  `resp/3`, `send_chunked/2`, and `send_file/3,4,5` for a plausible alternative.
  A surviving mutant means the tests accept the changed status.

      put_status(conn, :ok)            # → :created / :no_content
      put_status(conn, 200)            # → 201 / 204
      put_status(conn, :unauthorized)  # → :forbidden
      send_resp(conn, :not_found, "")  # → :gone / :forbidden

  The swap preserves the literal's form. Mutare prunes built-in literal mutants at sites
  where this family emits a swap. Matches each call written directly, aliased, or bare-imported
  (from `use Plug.Builder` / `use Plug.Router`, or Phoenix's `use MyAppWeb, :controller`).

  ## Configurable

  Configure a mutator instance with `{module, swaps: %{...}}`. An entry replaces this
  family's default alternatives for that literal, and `[]` disables this family's swaps
  for it. The enabled built-in literal families can still mutate an argument when this
  family emits no swap.

  Configure atom and integer spellings independently, with siblings of the same form
  (`ok: [:created]` or `200 => [201]`). Malformed options raise an argument error when
  Mutare resolves the instance, as does a sibling equal to its own status (that mutant
  would change nothing) or a sibling listed twice. Use integer codes in `100..999` and
  reason atoms recognized by the target project's Plug.

  Configuring a family means listing it yourself, so expand `Mutare.Plug.all/0` into its
  members and replace the `Status` entry:

      # .mutare.exs — narrow :ok to one sibling, skip :no_content in this family, add a teapot
      [
        mutators: [
          :builtins,
          Mutare.Plug.Halt,
          {Mutare.Plug.Status,
           swaps: %{ok: [:created], no_content: [], im_a_teapot: [:bad_request]}},
          Mutare.Plug.Session,
          Mutare.Plug.Header,
          Mutare.Plug.Cookie,
          Mutare.Plug.Body
        ]
      ]

  An unconfigured instance — `Mutare.Plug.Status`, or the one in `Mutare.Plug.all/0`
  — uses the built-in table unchanged.
  """
  @behaviour Mutare.Mutator

  alias Mutare.AST
  alias Mutare.Calls

  @typep swaps :: %{optional(atom()) => [atom()], optional(integer()) => [integer()]}

  # Each reason pairs its code with a directional list of plausible alternatives.
  @statuses %{
    # 2xx — which exact success was promised?
    ok: {200, [:created, :no_content]},
    created: {201, [:ok, :accepted]},
    accepted: {202, [:ok]},
    no_content: {204, [:ok]},
    # 3xx — redirect kind / permanence
    moved_permanently: {301, [:found]},
    found: {302, [:moved_permanently, :see_other]},
    see_other: {303, [:found]},
    temporary_redirect: {307, [:permanent_redirect]},
    permanent_redirect: {308, [:temporary_redirect]},
    not_modified: {304, [:ok]},
    # 4xx — the authorization and validation distinctions
    bad_request: {400, [:unprocessable_entity]},
    unauthorized: {401, [:forbidden]},
    forbidden: {403, [:unauthorized, :not_found]},
    not_found: {404, [:gone, :forbidden]},
    gone: {410, [:not_found]},
    method_not_allowed: {405, [:not_found]},
    not_acceptable: {406, [:bad_request]},
    conflict: {409, [:unprocessable_entity]},
    unprocessable_entity: {422, [:bad_request, :conflict]},
    too_many_requests: {429, [:service_unavailable]},
    # 5xx — server failure kind
    internal_server_error: {500, [:bad_gateway, :service_unavailable]},
    not_implemented: {501, [:internal_server_error]},
    bad_gateway: {502, [:service_unavailable, :internal_server_error]},
    service_unavailable: {503, [:bad_gateway, :internal_server_error]},
    gateway_timeout: {504, [:service_unavailable]}
  }

  @status_swaps Map.new(
                  Enum.flat_map(@statuses, fn {reason, {code, siblings}} ->
                    codes = Enum.map(siblings, &elem(Map.fetch!(@statuses, &1), 0))
                    [{reason, siblings}, {code, codes}]
                  end)
                )

  # The `Plug.Conn` calls that carry a swappable status. In every supported call, the
  # status sits at argument index 1 — the second positional argument:
  # `put_status(conn, status)`, `send_resp(conn, status, body)`, `send_file(conn, status,
  # path)`, and so on. The arity is call-specific so a wrong-arity call
  # (`put_status(c, :ok, :extra)`, `send_resp(c, :ok)`) resolves but contributes no
  # mutation.
  @status_calls MapSet.new([
                  {:put_status, 2},
                  {:send_resp, 3},
                  {:resp, 3},
                  {:send_chunked, 2},
                  {:send_file, 3},
                  {:send_file, 4},
                  {:send_file, 5}
                ])

  @impl Mutare.Mutator
  @spec name() :: :http_status
  def name, do: :http_status

  @impl Mutare.Mutator
  @spec init(term()) :: swaps()
  def init([]), do: @status_swaps

  def init(swaps: %{} = overrides) when not is_struct(overrides) do
    for {status, siblings} = entry <- overrides, reduce: @status_swaps do
      swaps ->
        if valid_swap_entry?(status, siblings) do
          Map.put(swaps, status, siblings)
        else
          raise ArgumentError,
                "invalid Mutare.Plug.Status :swaps entry #{inspect(entry)}. " <>
                  "Expected a reason atom with reason atom siblings, " <>
                  "or a status code in 100..999 with integer siblings in the same range, " <>
                  "each sibling distinct from its status and from the other siblings."
        end
    end
  end

  def init(opts) do
    raise ArgumentError,
          "invalid Mutare.Plug.Status options #{inspect(opts)}. Expected [] or [swaps: %{...}]."
  end

  @impl Mutare.Mutator
  @spec mutate(Macro.t(), Mutare.Mutator.context()) :: :skip | [Macro.t()]
  def mutate(node, %{config: swaps}) do
    case Calls.resolved_call(node) do
      {[:Plug, :Conn], call, args, rebuild} ->
        status_mutations(call, args, rebuild, swaps)

      _other ->
        :skip
    end
  end

  # The status is the second positional argument of every matched call — index 1 of
  # `put_status(conn, status)`, `send_resp(conn, status, body)`, `resp(conn, status, body)`;
  # a pipe stage is offered as that direct call, its piped conn at index 0. When the call is
  # at its expected arity and that argument holds a covered literal, emit one rebuilt call
  # per sibling. The single-argument rewrite lets Mutare prune generic literal mutants there.
  @status_index 1

  @spec status_mutations(atom(), [Macro.t()], (atom(), [Macro.t()] -> Macro.t()), swaps()) ::
          :skip | [Macro.t()]
  defp status_mutations(call, args, rebuild, swaps) do
    with true <- MapSet.member?(@status_calls, {call, length(args)}),
         status_node = Enum.at(args, @status_index),
         {:ok, status} <- AST.literal_value(status_node),
         [_ | _] = siblings <- Map.get(swaps, status) do
      Enum.map(siblings, fn sibling ->
        rebuild.(call, List.replace_at(args, @status_index, swap_status(status_node, sibling)))
      end)
    else
      _ -> :skip
    end
  end

  # Keep the position so calls still render inline. Build the token from the new value.
  @spec swap_status(Macro.t(), atom() | integer()) :: Macro.t()
  defp swap_status({:__block__, meta, [_value]}, sibling) do
    sibling
    |> AST.literal()
    |> Macro.update_meta(&Keyword.merge(&1, Keyword.take(meta, [:line, :column])))
  end

  defp swap_status(_bare_literal, sibling), do: AST.literal(sibling)

  defguardp is_reason_atom(status) when is_atom(status) and status not in [true, false, nil]

  defp valid_swap_entry?(status, siblings)
       when is_reason_atom(status) and is_integer(length(siblings)),
       do: Enum.all?(siblings, &is_reason_atom(&1)) and distinct?([status | siblings])

  defp valid_swap_entry?(status, siblings)
       when status in 100..999 and is_integer(length(siblings)),
       do: Enum.all?(siblings, &(&1 in 100..999)) and distinct?([status | siblings])

  defp valid_swap_entry?(_status, _siblings), do: false

  # A sibling equal to its status, or to another sibling, would add a redundant mutant.
  defp distinct?(statuses), do: Enum.uniq(statuses) == statuses
end
