defmodule Ragistry.Machine do
  @behaviour :ra_machine
  alias Ragistry.Server

  @type state :: %{
          entries: %{term() => [{pid(), term()}]},
          kind: :unique | :duplicate,
          meta: %{term() => term()}
        }

  @impl true
  def init(%{kind: kind}) when kind in [:unique, :duplicate] do
    %{entries: %{}, kind: kind, meta: %{}}
  end

  def count(name) do
    server = Server.id(name)
    {:ok, count, _} = :ra.consistent_query(server, {__MODULE__, :query_count, []})
    count
  end

  def count_match(name, key, pattern, guards \\ []) do
    :ets.match_spec_compile([{{:_, pattern}, guards, [true]}])
    server = Server.id(name)

    {:ok, count, _} =
      :ra.consistent_query(server, {__MODULE__, :query_count_match, [key, pattern, guards]})

    count
  end

  def count_select(name, spec) do
    :ets.match_spec_compile(spec)
    server = Server.id(name)
    {:ok, count, _} = :ra.consistent_query(server, {__MODULE__, :query_count_select, [spec]})
    count
  end

  def delete_meta(name, key) do
    server = Server.id(name)
    {:ok, :ok, _} = :ra.process_command(server, {:delete_meta, key})
    :ok
  end

  def dispatch(name, key, mfa_or_fun) do
    lookup(name, key) |> apply_mfa_or_fun(mfa_or_fun)
    :ok
  end

  def keys(name, pid) do
    server = Server.id(name)
    {:ok, keys, _} = :ra.consistent_query(server, {__MODULE__, :query_keys, [pid]})
    keys
  end

  def match(name, key, pattern, guards \\ []) do
    :ets.match_spec_compile([{{:_, pattern}, guards, [true]}])
    server = Server.id(name)

    {:ok, matches, _} =
      :ra.consistent_query(server, {__MODULE__, :query_match, [key, pattern, guards]})

    matches
  end

  def meta(name, key) do
    server = Server.id(name)
    {:ok, value, _} = :ra.consistent_query(server, {__MODULE__, :query_get_meta, [key]})
    value
  end

  def put_meta(name, key, value) do
    server = Server.id(name)
    {:ok, :ok, _} = :ra.process_command(server, {:put_meta, key, value})
    :ok
  end

  def select(name, spec) do
    :ets.match_spec_compile(spec)
    server = Server.id(name)
    {:ok, results, _} = :ra.consistent_query(server, {__MODULE__, :query_select, [spec]})
    results
  end

  def unregister_match(name, key, pattern, guards \\ []) do
    :ets.match_spec_compile([{{self(), pattern}, guards, [true]}])
    server = Server.id(name)
    {:ok, :ok, _} = :ra.process_command(server, {:unregister_match, key, pattern, guards, self()})
    :ok
  end

  def update_value(name, key, callback) when is_function(callback, 1) do
    server = Server.id(name)

    {:ok, current, _} =
      :ra.consistent_query(server, {__MODULE__, :value_for_update, [key, self()]})

    case current do
      {:ok, old_value} ->
        # Don't replicate executable callbacks.
        new_value = callback.(old_value)

        {:ok, result, _} =
          :ra.process_command(server, {:replace_value, key, self(), old_value, new_value})

        result

      :error ->
        :error

      {:error, :duplicate_registry} ->
        raise ArgumentError, "update_value/3 is not supported for duplicate registries"
    end
  end

  @doc false
  def value_for_update(key, pid, %{kind: :unique} = state) do
    case Map.get(state.entries, key) do
      [{^pid, value}] -> {:ok, value}
      _ -> :error
    end
  end

  def value_for_update(_key, _pid, %{kind: :duplicate}), do: {:error, :duplicate_registry}
  def value_for_update(_key, _pid, %{kind: nil}), do: :error

  def values(name, key, pid) do
    server = Server.id(name)
    {:ok, values, _} = :ra.consistent_query(server, {__MODULE__, :query_values, [key, pid]})
    values
  end

  def register(name, key, value) do
    server = Server.id(name)

    case :ra.process_command(server, {:register, key, self(), value}) do
      {:ok, :ok, _} -> :ok
      {:ok, {:error, reason}, _} -> {:error, reason}
      error -> error
    end
  end

  def unregister(name, key) do
    server = Server.id(name)
    :ra.process_command(server, {:unregister, key, self()})
    :ok
  end

  def lookup(name, key) do
    server = Server.id(name)

    case :ra.consistent_query(server, {__MODULE__, :query_lookup, [key]}) do
      {:ok, entries, _} -> entries
      error -> raise error
    end
  end

  # Used by Ragistry.Machine.register/3
  @impl true
  def apply(_meta, {:register, key, pid, value}, %{kind: :unique} = state) do
    case Map.get(state.entries, key, []) do
      [] ->
        state = put_in(state.entries[key], [{pid, value}])
        {state, :ok, [{:monitor, :process, pid}]}

      [{existing_pid, _value}] ->
        {state, {:error, {:already_registered, existing_pid}}, []}
    end
  end

  # Used by Ragistry.Machine.register/3
  def apply(_meta, {:register, key, pid, value}, %{kind: :duplicate} = state) do
    effects =
      if Map.get(state.entries, key) == nil do
        [{:monitor, :process, pid}]
      else
        []
      end

    state =
      update_in(state.entries[key], fn entries ->
        [{pid, value} | entries || []]
      end)

    {state, :ok, effects}
  end

  # Used by Ragistry.Machine.unregister/2
  def apply(_meta, {:unregister, key, pid}, state) do
    remaining = Enum.reject(Map.get(state.entries, key, []), fn {p, _} -> p == pid end)
    {%{state | entries: put_entries(state.entries, key, remaining)}, :ok, []}
  end

  # Used by Ragistry.Machine.unregister_match/4
  def apply(_meta, {:unregister_match, key, pattern, guards, pid}, state) do
    compiled_ms = :ets.match_spec_compile([{{pid, pattern}, guards, [true]}])

    remaining =
      state.entries
      |> Map.get(key, [])
      |> Enum.reject(fn entry ->
        :ets.match_spec_run([entry], compiled_ms) == [true]
      end)

    {%{state | entries: put_entries(state.entries, key, remaining)}, :ok, []}
  rescue
    ArgumentError -> {state, {:error, :invalid_match_spec}, []}
  end

  # Used internally for process monitoring
  def apply(_meta, {:down, pid, _reason}, state) do
    # Filter out entries for the downed process
    new_entries =
      Enum.reduce(state.entries, %{}, fn {key, entries}, acc ->
        remaining = Enum.reject(entries, fn {p, _} -> p == pid end)
        put_entries(acc, key, remaining)
      end)

    new_state = %{state | entries: new_entries}
    {new_state, :ok, []}
  end

  # Used by Ragistry.Machine.delete_meta/2
  def apply(_meta, {:delete_meta, key}, state) do
    new_state = update_in(state.meta, &Map.delete(&1, key))
    {new_state, :ok, []}
  end

  # Used by Ragistry.Machine.put_meta/3
  def apply(_meta, {:put_meta, key, value}, state) do
    new_state = put_in(state.meta[key], value)
    {new_state, :ok, []}
  end

  # Used by Ragistry.Machine.update_value/3
  def apply(_meta, {:replace_value, key, pid, old_value, new_value}, state) do
    case Map.get(state.entries, key) do
      [{^pid, ^old_value}] when state.kind == :unique ->
        {put_in(state.entries[key], [{pid, new_value}]), {new_value, old_value}, []}

      _ ->
        {state, :error, []}
    end
  end

  @doc false
  def query_lookup(key, state) do
    Map.get(state.entries, key, [])
  end

  @doc false
  def query_count(state) do
    Enum.reduce(state.entries, 0, fn {_key, entries}, total ->
      total + length(entries)
    end)
  end

  @doc false
  def query_count_match(key, pattern, guards, state) do
    match_spec = [{{:_, pattern}, guards, [~c"$_"]}]
    compiled_ms = :ets.match_spec_compile(match_spec)

    state.entries
    |> Map.get(key, [])
    |> Enum.count(fn entry ->
      case :ets.match_spec_run([entry], compiled_ms) do
        [_] -> true
        [] -> false
      end
    end)
  rescue
    ArgumentError -> {:error, :invalid_match_spec}
  end

  @doc false
  def query_count_select(spec, state) do
    compiled_ms = :ets.match_spec_compile(spec)

    state.entries
    |> Enum.flat_map(fn {key, entries} ->
      entries
      |> Enum.map(fn {pid, value} -> {key, pid, value} end)
      |> :ets.match_spec_run(compiled_ms)
    end)
    |> Enum.count(&(&1 === true))
  rescue
    ArgumentError -> {:error, :invalid_match_spec}
  end

  @doc false
  def query_keys(pid, state) do
    for {key, entries} <- state.entries,
        {entry_pid, _value} <- entries,
        entry_pid == pid,
        do: key
  end

  @doc false
  def query_match(key, pattern, guards, state) do
    # Create match spec that matches on the {pid, value} structure
    match_spec = [{{:_, pattern}, guards, [~c"$_"]}]
    compiled_ms = :ets.match_spec_compile(match_spec)

    state.entries
    |> Map.get(key, [])
    |> Enum.filter(fn entry ->
      case :ets.match_spec_run([entry], compiled_ms) do
        [_] -> true
        [] -> false
      end
    end)
  rescue
    ArgumentError -> {:error, :invalid_match_spec}
  end

  @doc false
  def query_get_meta(key, state) do
    Map.fetch(state.meta, key)
  end

  @doc false
  def query_select(spec, state) do
    compiled_ms = :ets.match_spec_compile(spec)

    state.entries
    |> Enum.flat_map(fn {key, entries} ->
      entries
      |> Enum.map(fn {pid, value} -> {key, pid, value} end)
      |> :ets.match_spec_run(compiled_ms)
    end)
  rescue
    ArgumentError -> {:error, :invalid_match_spec}
  end

  @doc false
  def query_values(key, pid, state) do
    state.entries
    |> Map.get(key, [])
    |> Enum.filter(fn {p, _} -> p == pid end)
    |> Enum.map(fn {_, value} -> value end)
  end

  # Functions used for "via" registration
  def whereis_name({registry, key}) do
    case lookup(registry, key) do
      [{pid, _value}] -> pid
      _ -> :undefined
    end
  end

  def whereis_name({registry, key, _value}), do: whereis_name({registry, key})

  def register_name({registry, key}, pid), do: register_name({registry, key, nil}, pid)

  def register_name({registry, key, value}, _pid) do
    case register(registry, key, value) do
      :ok -> :yes
      _ -> :no
    end
  end

  def unregister_name({registry, key}), do: unregister(registry, key)
  def unregister_name({registry, key, _value}), do: unregister_name({registry, key})

  # Internal functions
  defp put_entries(entries, key, []), do: Map.delete(entries, key)
  defp put_entries(entries, key, remaining), do: Map.put(entries, key, remaining)

  defp apply_mfa_or_fun([], _) do
    :ok
  end

  defp apply_mfa_or_fun(xs, {m, f, a}) do
    Kernel.apply(m, f, [xs | a])
  end

  defp apply_mfa_or_fun(xs, fun) do
    fun.(xs)
  end
end
