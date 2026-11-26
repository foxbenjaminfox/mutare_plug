defmodule Mutare.Plug.StatusTest do
  @moduledoc """
  Tests status literal swaps, pipe handling, and overlap with built-in mutators.
  """
  use ExUnit.Case, async: true

  import Mutare.Test

  alias Mutare.Mutator.Dispatch
  alias Mutare.Plug.Status

  defp status_diffs(source), do: diffs_for(source, [Status], :http_status)

  # The same, for a `{Status, opts}` configured instance (see "configurable :swaps table").
  defp configured_diffs(source, opts), do: diffs_for(source, [{Status, opts}], :http_status)

  # Wrap a controller body in a module importing `Plug.Conn`, the `use ..., :controller` form.
  defp controller(body), do: "defmodule MyController do\n  import Plug.Conn\n\n#{body}\nend\n"

  # The node path fed a *bare* (non-`:__block__`-wrapped) atom status — the shape a hand-built
  # `quote`/`Macro` AST carries. `Mutare.AST.parse!` (so `node_mutations/2` too) always wraps
  # atom literals in `:__block__`, so this is the only way to reach the bare-atom fallbacks in
  # `swap_status/2` (the `AST.literal/1` branch).
  defp bare_node_mutations(node, mutators) do
    for %Dispatch.Result{node: mutated} <-
          Dispatch.mutations(node, List.wrap(mutators)),
        do: Mutare.AST.to_string(mutated)
  end

  describe "the curated swap table" do
    test "2xx success granularity (:ok → :created / :no_content)" do
      source = "defmodule C do\n  def show(c), do: Plug.Conn.put_status(c, :ok)\nend\n"

      assert status_diffs(source) == [
               {"Plug.Conn.put_status(c, :ok)", "Plug.Conn.put_status(c, :created)"},
               {"Plug.Conn.put_status(c, :ok)", "Plug.Conn.put_status(c, :no_content)"}
             ]
    end

    test "the authorization distinction (:unauthorized → :forbidden)" do
      source = "defmodule C do\n  def show(c), do: Plug.Conn.put_status(c, :unauthorized)\nend\n"

      assert status_diffs(source) ==
               [{"Plug.Conn.put_status(c, :unauthorized)", "Plug.Conn.put_status(c, :forbidden)"}]
    end

    test "a bare imported put_status(...) (use-style) swaps the atom status" do
      source = controller("  def show(conn), do: put_status(conn, :unauthorized)")

      assert status_diffs(source) ==
               [{"put_status(conn, :unauthorized)", "put_status(conn, :forbidden)"}]
    end

    test "an aliased C.put_status(...) swaps the atom status" do
      source = """
      defmodule C do
        alias Plug.Conn, as: PC
        def show(c), do: PC.put_status(c, :unauthorized)
      end
      """

      assert status_diffs(source) ==
               [{"PC.put_status(c, :unauthorized)", "PC.put_status(c, :forbidden)"}]
    end

    test "the validation distinction (:bad_request → :unprocessable_entity)" do
      source = "defmodule C do\n  def show(c), do: Plug.Conn.put_status(c, :bad_request)\nend\n"

      assert status_diffs(source) ==
               [
                 {"Plug.Conn.put_status(c, :bad_request)",
                  "Plug.Conn.put_status(c, :unprocessable_entity)"}
               ]
    end

    test "each known status yields non-empty swaps, never the original and never :mutare" do
      for key <- [:ok, :created, :not_found, :forbidden, :internal_server_error] do
        source =
          "defmodule C do\n  def show(c), do: Plug.Conn.put_status(c, #{inspect(key)})\nend\n"

        diffs = status_diffs(source)
        assert diffs != []
        refute Enum.any?(diffs, fn {_o, m} -> String.contains?(m, ":mutare") end)
        refute Enum.any?(diffs, fn {o, m} -> o == m end)
      end
    end
  end

  describe "send_resp/3 and resp/3 — the same status seam" do
    test "send_resp/3 swaps its atom status (the second positional argument)" do
      source =
        "defmodule C do\n  def show(c), do: Plug.Conn.send_resp(c, :not_found, \"\")\nend\n"

      assert status_diffs(source) == [
               {"Plug.Conn.send_resp(c, :not_found, \"\")",
                "Plug.Conn.send_resp(c, :gone, \"\")"},
               {"Plug.Conn.send_resp(c, :not_found, \"\")",
                "Plug.Conn.send_resp(c, :forbidden, \"\")"}
             ]
    end

    test "resp/3 swaps its atom status" do
      source = "defmodule C do\n  def show(c), do: Plug.Conn.resp(c, :unauthorized, \"\")\nend\n"

      assert status_diffs(source) ==
               [{"Plug.Conn.resp(c, :unauthorized, \"\")", "Plug.Conn.resp(c, :forbidden, \"\")"}]
    end

    test "send_resp/3 swaps its integer status" do
      source = "defmodule C do\n  def show(c), do: Plug.Conn.send_resp(c, 404, \"\")\nend\n"

      assert status_diffs(source) == [
               {"Plug.Conn.send_resp(c, 404, \"\")", "Plug.Conn.send_resp(c, 410, \"\")"},
               {"Plug.Conn.send_resp(c, 404, \"\")", "Plug.Conn.send_resp(c, 403, \"\")"}
             ]
    end

    test "a send_resp of an unexpected arity is left alone" do
      source = "defmodule C do\n  def show(c), do: Plug.Conn.send_resp(c, :ok)\nend\n"
      assert status_diffs(source) == []
    end
  end

  describe "send_chunked/2 and send_file/3,4,5 — the same status seam" do
    test "send_chunked/2 swaps its atom status" do
      source = """
      defmodule C do
        def show(c), do: Plug.Conn.send_chunked(c, :not_found)
      end
      """

      assert status_diffs(source) == [
               {"Plug.Conn.send_chunked(c, :not_found)", "Plug.Conn.send_chunked(c, :gone)"},
               {"Plug.Conn.send_chunked(c, :not_found)", "Plug.Conn.send_chunked(c, :forbidden)"}
             ]
    end

    test "send_file/3 swaps its atom status" do
      source = """
      defmodule C do
        def show(c), do: Plug.Conn.send_file(c, :ok, "/tmp/a")
      end
      """

      assert status_diffs(source) == [
               {"Plug.Conn.send_file(c, :ok, \"/tmp/a\")",
                "Plug.Conn.send_file(c, :created, \"/tmp/a\")"},
               {"Plug.Conn.send_file(c, :ok, \"/tmp/a\")",
                "Plug.Conn.send_file(c, :no_content, \"/tmp/a\")"}
             ]
    end

    test "send_file/4 swaps its atom status" do
      source = """
      defmodule C do
        def show(c), do: Plug.Conn.send_file(c, :unauthorized, "/tmp/a", 0)
      end
      """

      assert status_diffs(source) == [
               {"Plug.Conn.send_file(c, :unauthorized, \"/tmp/a\", 0)",
                "Plug.Conn.send_file(c, :forbidden, \"/tmp/a\", 0)"}
             ]
    end

    test "send_file/5 swaps its atom status" do
      source = """
      defmodule C do
        def show(c), do: Plug.Conn.send_file(c, :unauthorized, "/tmp/a", 0, 10)
      end
      """

      assert status_diffs(source) == [
               {"Plug.Conn.send_file(c, :unauthorized, \"/tmp/a\", 0, 10)",
                "Plug.Conn.send_file(c, :forbidden, \"/tmp/a\", 0, 10)"}
             ]
    end

    test "piped send_file/3 finds the status at index 1, after the piped conn" do
      source = controller("  def show(conn), do: conn |> send_file(:not_found, \"/tmp/a\")")

      assert status_diffs(source) == [
               {"send_file(:not_found, \"/tmp/a\")", "send_file(:gone, \"/tmp/a\")"},
               {"send_file(:not_found, \"/tmp/a\")", "send_file(:forbidden, \"/tmp/a\")"}
             ]
    end
  end

  describe "configurable :swaps table" do
    @ok "defmodule C do\n  def show(c), do: Plug.Conn.put_status(c, :ok)\nend\n"

    test "a listed status replaces its built-in siblings" do
      assert configured_diffs(@ok, swaps: %{ok: [:accepted]}) ==
               [{"Plug.Conn.put_status(c, :ok)", "Plug.Conn.put_status(c, :accepted)"}]
    end

    test "an empty sibling list disables this family's swaps for a status" do
      assert configured_diffs(@ok, swaps: %{ok: []}) == []

      assert diffs_for(@ok, [{Status, swaps: %{ok: []}}, :convention], :convention) ==
               [{":ok", ":error"}]
    end

    test "a status absent from the built-in table can be added" do
      source = "defmodule C do\n  def show(c), do: Plug.Conn.put_status(c, :im_a_teapot)\nend\n"

      assert configured_diffs(source, swaps: %{im_a_teapot: [:bad_request]}) ==
               [
                 {"Plug.Conn.put_status(c, :im_a_teapot)",
                  "Plug.Conn.put_status(c, :bad_request)"}
               ]
    end

    test "a status the config omits keeps its built-in siblings" do
      source = "defmodule C do\n  def show(c), do: Plug.Conn.put_status(c, :unauthorized)\nend\n"

      assert configured_diffs(source, swaps: %{ok: [:accepted]}) ==
               [{"Plug.Conn.put_status(c, :unauthorized)", "Plug.Conn.put_status(c, :forbidden)"}]
    end

    test "an integer override applies to the integer spelling" do
      source = "defmodule C do\n  def show(c), do: Plug.Conn.put_status(c, 200)\nend\n"
      opts = [swaps: %{200 => [202]}]

      assert configured_diffs(source, opts) ==
               [{"Plug.Conn.put_status(c, 200)", "Plug.Conn.put_status(c, 202)"}]

      assert configured_diffs(@ok, opts) == status_diffs(@ok)
    end

    test "malformed options raise when Mutare resolves the instance" do
      for opts <- [[swpas: %{}], [swaps: "nonsense"], %{not: :keyword}] do
        assert_raise ArgumentError, ~r/invalid Mutare.Plug.Status options/, fn ->
          Mutare.Mutators.resolve([{Status, opts}])
        end
      end
    end

    test "malformed entries raise when Mutare resolves the instance" do
      for overrides <- [
            %{ok: [:accepted], bad: :not_a_list},
            %{ok: [201]},
            %{200 => [:created]},
            %{200 => [0]},
            %{0 => [200]},
            %{ok: [:created | :bad]},
            %{ok: [:created, :ok]},
            %{200 => [200]},
            %{ok: [:created, :created]},
            %{200 => [201, 201]}
          ] do
        assert_raise ArgumentError, ~r/invalid Mutare.Plug.Status :swaps entry/, fn ->
          Mutare.Mutators.resolve([{Status, swaps: overrides}])
        end
      end
    end

    test "configured siblings are trusted as-is, not checked against real statuses" do
      # The package matches Plug.Conn by name and never calls into it;
      # a configured sibling is likewise trusted to be a valid status (an invalid one is the
      # user's own crashing mutant), so a well-formed atom is emitted exactly as written.
      assert configured_diffs(@ok, swaps: %{ok: [:totally_made_up]}) ==
               [{"Plug.Conn.put_status(c, :ok)", "Plug.Conn.put_status(c, :totally_made_up)"}]
    end

    test "boolean and nil literals are skipped in source and rejected in configuration" do
      for value <- [true, false, nil] do
        assert node_mutations("Plug.Conn.put_status(conn, #{inspect(value)})", Status) == []

        for overrides <- [%{value => [:ok]}, %{ok: [value]}] do
          assert_raise ArgumentError, ~r/invalid Mutare.Plug.Status :swaps entry/, fn ->
            Mutare.Mutators.resolve([{Status, swaps: overrides}])
          end
        end
      end
    end
  end

  describe "pipe awareness" do
    test "a piped put_status finds the status after the piped conn" do
      source = controller("  def show(conn), do: conn |> put_status(:not_found)")

      assert status_diffs(source) == [
               {"put_status(:not_found)", "put_status(:gone)"},
               {"put_status(:not_found)", "put_status(:forbidden)"}
             ]
    end

    test "a piped send_resp supersedes integer leaves at the status argument" do
      source = controller("  def show(conn, body), do: conn |> send_resp(200, body)")
      mutations = diffs(source, [:builtins, Status])

      assert for({:http_status, original, mutated} <- mutations, do: {original, mutated}) == [
               {"send_resp(200, body)", "send_resp(201, body)"},
               {"send_resp(200, body)", "send_resp(204, body)"}
             ]

      refute Enum.any?(mutations, &match?({:integer, "200", _}, &1))
    end

    test "a piped send_resp finds the status at index 1 (the piped conn is index 0)" do
      source = controller("  def show(conn), do: conn |> send_resp(:not_found, \"\")")

      assert status_diffs(source) == [
               {"send_resp(:not_found, \"\")", "send_resp(:gone, \"\")"},
               {"send_resp(:not_found, \"\")", "send_resp(:forbidden, \"\")"}
             ]
    end
  end

  describe "scope — left to the literal families or skipped" do
    test "an unrecognised integer status remains eligible for built-in literal mutations" do
      source = "defmodule C do\n  def show(c), do: Plug.Conn.put_status(c, 418)\nend\n"
      assert diffs(source, [:integer, Status]) == diffs(source, [:integer])
    end

    test "a variable status is not swapped" do
      source = "defmodule C do\n  def show(c, s), do: Plug.Conn.put_status(c, s)\nend\n"
      assert status_diffs(source) == []
    end

    test "an unrecognised status atom is not swapped" do
      source = "defmodule C do\n  def show(c), do: Plug.Conn.put_status(c, :im_a_teapot)\nend\n"
      assert status_diffs(source) == []
    end

    test "a put_status of an unexpected arity is left alone" do
      source = "defmodule C do\n  def show(c), do: Plug.Conn.put_status(c, :ok, :extra)\nend\n"
      assert status_diffs(source) == []
    end

    test "a non-put_status Plug.Conn call is untouched" do
      source = "defmodule C do\n  def show(c), do: Plug.Conn.assign(c, :status, :ok)\nend\n"
      assert status_diffs(source) == []
    end
  end

  describe "superseding the crashing atom leaves (Overlap)" do
    test "with :atom also enabled, only the valid swaps remain — no :mutare leaf" do
      source = "defmodule C do\n  def show(c), do: Plug.Conn.put_status(c, :ok)\nend\n"
      pairs = diffs_for(source, [Status, :atom], :http_status)
      atom_pairs = diffs_for(source, [Status, :atom], :atom)

      assert pairs == [
               {"Plug.Conn.put_status(c, :ok)", "Plug.Conn.put_status(c, :created)"},
               {"Plug.Conn.put_status(c, :ok)", "Plug.Conn.put_status(c, :no_content)"}
             ]

      # The redundant crashing `:ok -> :mutare` leaf is pruned at that range.
      refute Enum.any?(atom_pairs, fn {_o, m} -> String.contains?(m, ":mutare") end)
    end

    test "the ConventionAtom :ok -> :error leaf is also superseded (it crashes as a status)" do
      # `:ok` is a convention atom, so the built-in swap is `:ok -> :error` (not `:mutare`) —
      # but `:error` is not a valid status either, so it crashes. http_status covers the same
      # range, so Overlap prunes it: no surviving `put_status(c, :error)` mutant.
      source = "defmodule C do\n  def show(c), do: Plug.Conn.put_status(c, :ok)\nend\n"
      convention_pairs = diffs_for(source, [Status, :convention], :convention)

      assert convention_pairs == []
    end
  end

  describe "pure-AST node path (mutations/3)" do
    test "qualified put_status swaps the atom status" do
      assert node_mutations("Plug.Conn.put_status(conn, :ok)", Status) == [
               "Plug.Conn.put_status(conn, :created)",
               "Plug.Conn.put_status(conn, :no_content)"
             ]
    end

    test "qualified send_resp swaps the atom status" do
      assert node_mutations("Plug.Conn.send_resp(conn, :not_found, \"\")", Status) == [
               "Plug.Conn.send_resp(conn, :gone, \"\")",
               "Plug.Conn.send_resp(conn, :forbidden, \"\")"
             ]
    end

    test "a bare (non-block-wrapped) atom status swaps via the AST.literal fallback" do
      # `Plug.Conn.put_status(conn, :ok)` with `:ok` as a bare atom, not Sourceror's
      # `{:__block__, _, [:ok]}` — exercises `swap_status/2`'s `AST.literal/1` branch.
      node =
        {{:., [], [{:__aliases__, [], [:Plug, :Conn]}, :put_status]}, [], [{:conn, [], nil}, :ok]}

      assert bare_node_mutations(node, Status) == [
               "Plug.Conn.put_status(conn, :created)",
               "Plug.Conn.put_status(conn, :no_content)"
             ]
    end
  end

  test "every embedded mutant compiles" do
    source = """
    defmodule StatusCompileDemo do
      import Plug.Conn

      def create(conn) do
        conn
        |> put_status(:created)
        |> put_status(:unauthorized)
      end

      def send_it(conn), do: send_resp(conn, :not_found, "")
      def resp_it(conn), do: resp(conn, :unauthorized, "")
      def chunk_it(conn), do: send_chunked(conn, :ok)
      def file_it(conn), do: send_file(conn, :not_found, "/tmp/a")
      def file_offset_it(conn), do: send_file(conn, :unauthorized, "/tmp/a", 0)
      def file_range_it(conn), do: send_file(conn, :unauthorized, "/tmp/a", 0, 10)
    end
    """

    assert_metamutant_compiles(source, [Status])
  end
end
