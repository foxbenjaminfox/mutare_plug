defmodule Mutare.Plug.IntegrationTest do
  use ExUnit.Case, async: true

  import Mutare.Test

  @router """
  defmodule Router do
    use Plug.Router

    plug :match
    plug :dispatch

    get "/" do
      conn
      |> put_resp_cookie("theme", "dark", same_site: "Strict")
      |> send_resp(200, "ready")
    end
  end
  """

  test "selected status, body, and cookie mutants change a real Plug response" do
    {[router], sites} = compile_metamutant(@router, [:integer | Mutare.Plug.all()])

    request = fn ->
      conn = router.call(Plug.Test.conn(:get, "/"), router.init([]))
      {conn.status, conn.resp_body, Plug.Conn.get_resp_header(conn, "set-cookie")}
    end

    assert {200, "ready", [cookie]} = request.()
    assert cookie =~ "SameSite=Strict"

    send_resp = ~s|send_resp(200, "ready")|
    status = site_id(sites, {send_resp, ~s|send_resp(201, "ready")|})
    assert {201, "ready", [^cookie]} = with_active_mutant(status, request)
    refute Enum.any?(sites, &(&1.mutator == :integer and &1.original_code == "200"))

    body = site_id(sites, {send_resp, ~s|send_resp(200, "")|})
    assert {200, "", [^cookie]} = with_active_mutant(body, request)

    lax =
      site_id(
        sites,
        {~s|put_resp_cookie("theme", "dark", same_site: "Strict")|,
         ~s|put_resp_cookie("theme", "dark", same_site: "Lax")|}
      )

    assert {200, "ready", [lax_cookie]} = with_active_mutant(lax, request)
    assert lax_cookie =~ "SameSite=Lax"
    assert {200, "ready", [^cookie]} = request.()
  end
end
