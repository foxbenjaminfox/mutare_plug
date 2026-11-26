defmodule MutarePlugIntegration.MixProject do
  use Mix.Project

  def project do
    [
      app: :mutare_plug_integration,
      version: "0.0.0",
      deps: [
        {:mutare_plug, path: "../.."},
        {:plug, "~> 1.20"}
      ]
    ]
  end
end
