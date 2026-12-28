defmodule Graphboard.Web.Modules do
  @moduledoc "What this Graphboard is made of (`Graphboard.Modules`), in the order in which something goes through it, with the page where each is managed."
  use Phoenix.LiveView
  alias Graphboard.{Access, Modules}

  @impl true
  def mount(_params, %{"principal" => id}, socket) do
    {:ok, modules} = Modules.list(id)

    {:ok,
     assign(socket,
       page_title: "Modules",
       me: Access.me(id),
       kinds: Modules.kinds(),
       modules: Enum.group_by(modules, & &1["kind"])
     )}
  end

  @impl true
  def handle_info(_, s), do: {:noreply, s}

  @impl true
  def render(assigns) do
    ~H"""
    <main class="people sources">
      <header>
        <h1><.link navigate="/">Graphboard</.link></h1>
        <.link navigate="/ontologies" class="quiet">Ontologies</.link>
        <.link navigate="/sources" class="quiet">Sources</.link>
        <.link navigate="/people" class="quiet">People and access</.link>
        <span class="quiet">{@me["name"]}</span>
        <form method="post" action="/sign-out"><button>Sign out</button></form>
      </header>

      <section :for={{kind, title, does} <- @kinds} id={"kind-#{kind}"} class="card" aria-labelledby={"title-#{kind}"}>
        <h2 id={"title-#{kind}"}>{title}</h2>
        <p class="quiet">They {does}.</p>
        <p :if={!@modules[kind]} class="quiet">{if kind == "step" and !@me["admin"], do: "Only an admin sees these.", else: "There is none."}</p>
        <ul class="rows">
          <li :for={m <- @modules[kind] || []}>
            <span class="who"><b>{m["name"]}</b></span>
            <span :if={m["on"] != nil} class="state">{if m["on"], do: "on", else: "off"}</span>
            <span :if={m["version"]} class="quiet">{m["version"]}</span>
            <span class="amount quiet">{[m["reads"], m["gives"]] |> Enum.reject(&(&1 in [nil, ""])) |> Enum.join(" → ")}</span>
            <p :if={m["about"]} class="more">{m["about"]}</p>
            <p :if={m["settings"]} class="more quiet">Set by <code>{Enum.join(m["settings"], ", ")}</code></p>
          </li>
        </ul>
        <p :if={where = Enum.find_value(@modules[kind] || [], & &1["where"])}><.link navigate={where}>Manage them</.link></p>
      </section>
    </main>
    """
  end
end
