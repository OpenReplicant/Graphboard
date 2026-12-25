defmodule Graphboard.Ontology.Fetch do
  @moduledoc """
  A file from an address that the catalog has or an admin typed. Only https on port 443, and only to public addresses: every address
  that the name resolves to must be one, the connection is made to the address that was looked at, and each redirect is looked at again.
  There is a most for the size, the time and the redirects. No proxy of the environment is used.
  """

  @most 20_000_000
  @timeout 30_000
  @redirects 5

  @doc """
  `{:ok, body, address}`, where `address` is the one that gave it, or `{:error, why}`. Options: `:accept`, `:most` (bytes),
  `:timeout` (ms, for all of it); `:resolve` and `:request` stand in for the network in a test.
  """
  def get(url, opts \\ []) do
    task =
      Task.async(fn ->
        try do
          follow(url, opts, @redirects)
        catch
          {:fetch, why} -> {:error, why}
        end
      end)

    case Task.yield(task, opts[:timeout] || @timeout) || Task.shutdown(task, :brutal_kill) do
      {:ok, result} -> result
      _ -> {:error, "no answer within #{div(opts[:timeout] || @timeout, 1000)} s"}
    end
  end

  defp follow(url, opts, left) do
    uri = parse(url)
    ip = address(uri.host, opts[:resolve] || (&resolve/1))
    request = opts[:request] || (&request/4)

    case request.(ip, uri, opts[:accept] || "*/*", opts[:most] || @most) do
      {:ok, 200, _, body} ->
        {:ok, body, URI.to_string(uri)}

      {:ok, status, headers, _} when status in [301, 302, 303, 307, 308] ->
        cond do
          left == 0 -> {:error, "it redirects too often"}
          to = headers["location"] -> follow(merge(uri, to), opts, left - 1)
          true -> {:error, "#{uri.host} redirects to nowhere"}
        end

      {:ok, status, _, _} ->
        {:error, "#{uri.host} answered #{status}"}

      error ->
        error
    end
  end

  defp merge(uri, to) do
    URI.to_string(URI.merge(uri, to))
  rescue
    _ -> throw({:fetch, "#{uri.host} redirects to nowhere"})
  end

  defp parse(url) do
    with true <- is_binary(url) and byte_size(url) <= 2_000 and url =~ ~r/\A[!-~]+\z/,
         {:ok, %URI{scheme: "https", host: host, port: 443, userinfo: nil} = uri} when host not in [nil, ""] <-
           URI.new(url) do
      %{uri | fragment: nil}
    else
      _ -> throw({:fetch, "only an https address, on port 443 and without a name in it, is fetched"})
    end
  end

  defp address(host, resolve) do
    case resolve.(host) do
      [ip | _] = all ->
        if Enum.all?(all, &public?/1),
          do: ip,
          else: throw({:fetch, "#{host} is on this machine or a private network, and nothing is fetched from there"})

      [] ->
        throw({:fetch, "there is no address for #{host}"})
    end
  end

  defp resolve(host) do
    name = String.to_charlist(host)

    case :inet.parse_strict_address(name) do
      {:ok, ip} ->
        [ip]

      _ ->
        for family <- [:inet, :inet6], {:ok, all} <- [:inet.getaddrs(name, family, 5_000)], ip <- all, do: ip
    end
  end

  @doc false
  # whether an address is of the public internet
  def public?({a, b, c, _}) do
    not (a in [0, 10, 127] or a >= 224 or (a == 100 and b in 64..127) or (a == 169 and b == 254) or
           (a == 172 and b in 16..31) or (a == 192 and b == 168) or (a == 192 and b == 0 and c in [0, 2]) or
           (a == 192 and b == 88 and c == 99) or (a == 198 and b in [18, 19]) or (a == 198 and b == 51 and c == 100) or
           (a == 203 and b == 0 and c == 113))
  end

  # of IPv6 only global unicast, without those that hold an IPv4 address (6to4, Teredo) and the one for documents
  def public?({a, b, _, _, _, _, _, _}),
    do: a in 0x2000..0x3FFF and a != 0x2002 and not (a == 0x2001 and b in [0, 0xDB8]) and a != 0x3FFF

  # -- HTTP/1.1 over TLS, to the address given, for the name in the URI. `:httpc` would look the name up again.

  defp request(ip, uri, accept, most) do
    name = String.to_charlist(uri.host)

    tls = [
      :binary,
      active: false,
      verify: :verify_peer,
      cacerts: :public_key.cacerts_get(),
      depth: 10,
      packet_size: 16_384,
      customize_hostname_check: [match_fun: :public_key.pkix_verify_hostname_match_fun(:https)]
    ]

    tls = if match?({:ok, _}, :inet.parse_strict_address(name)), do: tls, else: [{:server_name_indication, name} | tls]
    family = if tuple_size(ip) == 8, do: [:inet6], else: []

    case :ssl.connect(ip, 443, family ++ tls, 10_000) do
      {:ok, socket} ->
        path = (uri.path || "/") <> if(uri.query, do: "?" <> uri.query, else: "")

        :ok =
          :ssl.send(socket, [
            "GET ",
            path,
            " HTTP/1.1\r\nhost: ",
            uri.host,
            "\r\nuser-agent: graphboard\r\naccept: ",
            accept,
            "\r\naccept-encoding: identity\r\nconnection: close\r\n\r\n"
          ])

        try do
          answer(socket, uri.host, most)
        after
          :ssl.close(socket)
        end

      {:error, why} ->
        {:error, "no connection to #{uri.host}: #{why |> inspect() |> String.slice(0, 200)}"}
    end
  end

  defp answer(socket, host, most) do
    :ok = :ssl.setopts(socket, packet: :http_bin)
    {:http_response, _, status, _} = recv(socket, host, 0)
    headers = headers(socket, host, %{}, 0)
    :ok = :ssl.setopts(socket, packet: :raw)

    cond do
      status != 200 ->
        {:ok, status, headers, ""}

      headers["content-encoding"] not in [nil, "identity"] ->
        {:error, "#{host} sends it compressed, which is not read"}

      String.downcase(headers["transfer-encoding"] || "") =~ "chunked" ->
        {:ok, 200, headers, chunks(socket, host, most, [], 0)}

      length = headers["content-length"] ->
        case Integer.parse(length) do
          {n, ""} when n > most -> too_large(most)
          {n, ""} when n >= 0 -> {:ok, 200, headers, exactly(socket, host, n)}
          _ -> {:error, "#{host} answers in a way that is not understood"}
        end

      true ->
        {:ok, 200, headers, all(socket, most, [], 0)}
    end
  end

  defp too_large(most), do: throw({:fetch, "the file is larger than #{div(most, 1_000_000)} MB"})

  defp recv(socket, host, n) do
    case :ssl.recv(socket, n, 15_000) do
      {:ok, {:http_error, _}} -> throw({:fetch, "#{host} does not answer as HTTP"})
      {:ok, got} -> got
      {:error, _} -> throw({:fetch, "#{host} stopped before its answer was whole"})
    end
  end

  defp headers(_, host, _, n) when n > 100, do: throw({:fetch, "#{host} sends too many headers"})

  defp headers(socket, host, got, n) do
    case recv(socket, host, 0) do
      :http_eoh -> got
      {:http_header, _, name, _, value} -> headers(socket, host, Map.put(got, String.downcase("#{name}"), value), n + 1)
    end
  end

  defp exactly(_, _, 0), do: ""

  defp exactly(socket, host, n) do
    # not more than 8 MB can be asked for at once
    Stream.unfold(n, fn
      0 -> nil
      left -> {recv(socket, host, min(left, 1_000_000)), left - min(left, 1_000_000)}
    end)
    |> Enum.to_list()
    |> IO.iodata_to_binary()
  end

  defp chunks(socket, host, most, parts, size) do
    :ok = :ssl.setopts(socket, packet: :line)
    line = recv(socket, host, 0)
    :ok = :ssl.setopts(socket, packet: :raw)

    case Integer.parse(line, 16) do
      {0, _} ->
        IO.iodata_to_binary(parts)

      {n, _} when n > 0 and size + n <= most ->
        part = exactly(socket, host, n)
        "\r\n" = exactly(socket, host, 2)
        chunks(socket, host, most, [parts, part], size + n)

      {n, _} when n > 0 ->
        too_large(most)

      _ ->
        throw({:fetch, "#{host} answers in a way that is not understood"})
    end
  end

  defp all(socket, most, parts, size) do
    case :ssl.recv(socket, 0, 15_000) do
      {:ok, part} when size + byte_size(part) <= most -> all(socket, most, [parts, part], size + byte_size(part))
      {:ok, _} -> too_large(most)
      {:error, :closed} -> IO.iodata_to_binary(parts)
      {:error, _} -> throw({:fetch, "the answer did not end"})
    end
  end
end
