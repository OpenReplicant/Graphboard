defmodule Graphboard.Ontology.FetchTest do
  use ExUnit.Case, async: true
  alias Graphboard.Ontology.Fetch

  test "only public addresses" do
    for ip <-
          ~w(0.0.0.0 10.1.2.3 127.0.0.1 100.64.0.1 169.254.169.254 172.16.0.1 172.31.255.255 192.168.1.1 224.0.0.1 255.255.255.255
                 :: ::1 ::ffff:127.0.0.1 ::ffff:8.8.8.8 fc00::1 fd12::1 fe80::1 ff02::1 2002:7f00:1:: 2001::1 2001:db8::1 64:ff9b::a00:1) do
      {:ok, parsed} = :inet.parse_address(to_charlist(ip))
      refute Fetch.public?(parsed), ip
    end

    for ip <- ~w(8.8.8.8 1.1.1.1 172.32.0.1 100.128.0.1 2606:4700::1111 2a00:1450:4001::2004) do
      {:ok, parsed} = :inet.parse_address(to_charlist(ip))
      assert Fetch.public?(parsed), ip
    end
  end

  # the network of a test: what each name resolves to, and what each address answers
  defp net(hosts, answers) do
    [
      resolve: &Map.get(hosts, &1, []),
      request: fn _, uri, _, _ -> Map.fetch!(answers, URI.to_string(uri)) end
    ]
  end

  test "https only, and each redirect is looked at again, with what its name resolves to" do
    hosts = %{"a.org" => [{8, 8, 8, 8}], "in.org" => [{10, 0, 0, 1}], "both.org" => [{8, 8, 8, 8}, {127, 0, 0, 1}]}
    to = fn there -> {:ok, 302, %{"location" => there}, ""} end

    answers = %{
      "https://a.org/ok" => {:ok, 200, %{}, "body"},
      "https://a.org/moved" => to.("/ok"),
      "https://a.org/plain" => to.("http://a.org/ok"),
      "https://a.org/inside" => to.("https://in.org/x"),
      "https://a.org/loop" => to.("https://a.org/loop")
    }

    get = &Fetch.get(&1, net(hosts, answers))
    assert {:ok, "body", "https://a.org/ok"} = get.("https://a.org/ok#part")
    assert {:ok, "body", "https://a.org/ok"} = get.("https://a.org/moved")
    assert {:error, "only an https" <> _} = get.("https://a.org/plain")
    assert {:error, why} = get.("https://a.org/inside")
    assert why =~ "private network"
    assert {:error, "it redirects too often"} = get.("https://a.org/loop")
    assert {:error, why} = get.("https://both.org/x")
    assert why =~ "private network"
    assert {:error, "there is no address for none.org"} = get.("https://none.org/x")

    for bad <- [
          "http://a.org/ok",
          "file:///etc/passwd",
          "https://u:p@a.org/ok",
          "https://a.org:8443/ok",
          "https://a.org/o k",
          "ftp://a.org",
          nil
        ],
        do: assert({:error, "only an https" <> _} = get.(bad))
  end

  test "an address given as numbers is looked at too, and there is a most for the time" do
    assert {:error, why} = Fetch.get("https://127.0.0.1/x")
    assert why =~ "private network"
    assert {:error, why} = Fetch.get("https://[::1]/x")
    assert why =~ "private network"

    slow = [resolve: fn _ -> [{8, 8, 8, 8}] end, request: fn _, _, _, _ -> Process.sleep(5_000) end, timeout: 100]
    assert {:error, "no answer within" <> _} = Fetch.get("https://a.org/", slow)
  end
end
