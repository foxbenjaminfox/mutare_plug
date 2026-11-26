# Mutare Plug

[![Hex.pm](https://img.shields.io/hexpm/v/mutare_plug.svg)](https://hex.pm/packages/mutare_plug)
[![Hexdocs](https://img.shields.io/badge/hexdocs-docs-blue.svg)](https://hexdocs.pm/mutare_plug)
[![CI](https://github.com/foxbenjaminfox/mutare_plug/actions/workflows/ci.yml/badge.svg?branch=master)](https://github.com/foxbenjaminfox/mutare_plug/actions/workflows/ci.yml)
[![License](https://img.shields.io/hexpm/l/mutare_plug.svg)](https://github.com/foxbenjaminfox/mutare_plug/blob/master/LICENSE)

Custom [Mutare](https://hex.pm/packages/mutare) mutators for the **Plug request surface** —
the `Plug.Conn` calls a plug, router, or controller action performs on the conn.

A plug returns a *transformed conn*, so its whole contract is **which conn-transforming call
ran** — the status/header/session/cookie it set, the body it sent, whether it halted. These
are exactly the calls a suite tends to under-assert: a test that checks "something happened"
but not *which* transformation leaves a gap. `mutare_plug` turns each such gap into a located
[Mutare](https://hex.pm/packages/mutare) survivor.

## The families

`Mutare.Plug.all/0` returns six mutator families:

| Family | Name | Mutation | The gap a survivor exposes |
| --- | --- | --- | --- |
| `Mutare.Plug.Halt` | `:plug_halt` | removes `Plug.Conn.halt/1` | no test depends on this plug *halting* — the classic authorization-bypass |
| `Mutare.Plug.Status` | `:http_status` | swaps a literal atom or integer status in `Plug.Conn.put_status/2`, `send_resp/3`, `resp/3`, `send_chunked/2`, and `send_file/3,4,5` for a plausible alternative (`:ok → :created`, `401 → 403`) | the tests accept the changed status |
| `Mutare.Plug.Session` | `:plug_session` | removes `Plug.Conn.put_session/3`, `delete_session/2`, `clear_session/1`, and `configure_session/2` | no test depends on the session mutation — removing `configure_session(conn, renew: true)` on login is the classic session-fixation bypass |
| `Mutare.Plug.Header` | `:resp_header` | removes `Plug.Conn.put_resp_header/3`, `delete_resp_header/2`, and `put_resp_content_type/2,3` | no test depends on the response header — or pins the content type |
| `Mutare.Plug.Cookie` | `:resp_cookie` | removes `Plug.Conn.put_resp_cookie/3,4` and `delete_resp_cookie/2,3`, flips explicit string `same_site:` values, and drops the `max_age:` option (persistent cookie → session cookie) | no test depends on the response cookie, its SameSite policy, or its lifetime |
| `Mutare.Plug.Body` | `:resp_body` | blanks the body argument of `Plug.Conn.send_resp/3` and `resp/3` to `""` | no test reads the response body |

Each family matches its call written directly (`Plug.Conn.halt(conn)`), aliased, or
bare-imported (`halt(conn)`, the form `use Plug.Builder` / `use Plug.Router` — or Phoenix's
`use MyAppWeb, :controller` — produces).

## Usage

`mutare_plug` uses the [Mutare](https://hex.pm/packages/mutare) engine, so add both as
`:dev`/`:test` dependencies:

```elixir
# mix.exs
defp deps do
  [
    {:mutare, "~> 0.5.0", only: [:dev, :test], runtime: false},
    {:mutare_plug, "~> 0.2", only: [:dev, :test], runtime: false}
  ]
end
```

Then list the families in `.mutare.exs`. Setting `:mutators` **replaces** Mutare's default
set, so include the `:builtins` family to keep the built-ins on:

```elixir
# .mutare.exs
[mutators: [:builtins] ++ Mutare.Plug.all()]
```

Run it the usual way:

```
mix mutare
```

A Phoenix app adds the companion [`mutare_phoenix`](https://hex.pm/packages/mutare_phoenix)
on top for the `Phoenix.Controller` surface (see "Scope").

## Configuring a family

Configure `:http_status` with `{module, swaps: %{...}}`. An entry replaces this family's
default alternatives for that literal. An empty list disables this family's swaps for it.
Enabled built-in literal families can still mutate an argument when this family emits no
swap. To configure the family, expand `Mutare.Plug.all/0` and replace the status entry.

```elixir
# .mutare.exs — narrow :ok to one sibling, skip :no_content in this family, add a teapot
[
  mutators: [
    :builtins,
    Mutare.Plug.Halt,
    {Mutare.Plug.Status, swaps: %{ok: [:created], no_content: [], im_a_teapot: [:bad_request]}},
    Mutare.Plug.Session,
    Mutare.Plug.Header,
    Mutare.Plug.Cookie,
    Mutare.Plug.Body
  ]
]
```

Mutare rejects malformed options at startup, including a sibling equal to its own status
(that mutant would change nothing) or a sibling listed twice. Configure atom and integer
spellings independently (`ok: [:created]` or `200 => [201]`). Use integer codes in
`100..999` and reason atoms recognized by the target project's Plug.

## How status swaps interact with the built-ins

Mutare's generic literal swaps can produce invalid statuses such as `:error`, `:mutare`, or
`0`. Where `:http_status` supplies a replacement, Mutare prunes the built-in literal
mutations at that argument. `:resp_body` works the same way for a literal body. Its
whole-call blank covers the string node, so the built-in string family's sentinel leaves
there are pruned automatically and one clean "is the body read?" mutant remains.

## Example

[`examples/demo`](https://github.com/foxbenjaminfox/mutare_plug/tree/HEAD/examples/demo) is
a standalone mini-project — an auth plug and a few request handlers over a tiny `Plug.Conn`
stand-in — with deliberate test gaps that surface survivors in the halt/status/body
families. From the repo root:

```
mix compile
mix mutare examples/demo
```

## Scope

This package mutates `Plug.Conn` calls only. The companion `mutare_phoenix` handles
the `Phoenix.Controller` surface (`redirect/2`'s status, and the defensive `:skip`
routing for Phoenix's compile-time macros). It depends on this package the way
`phoenix` depends on `plug`;
`mutare_phoenix_live_view` adds support for LiveView.

## License

MIT — see [LICENSE](LICENSE).
