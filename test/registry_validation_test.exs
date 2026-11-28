defmodule Ragistry.RegistryValidationTest do
  use ExUnit.Case
  alias Ragistry.Test.RegistryScenario, as: Scenario

  test "malformed match specifications are rejected before entering the log" do
    Scenario.with_ragistry(:unique, fn name ->
      :ok = Ragistry.register(name, :key, :value)
      server = Ragistry.Server.id(name)
      replica = Process.whereis(elem(server, 0))
      {:ok, before, _} = :ra.member_overview(server)

      for {operation, args} <- [
            select: [[:invalid]],
            count_select: [[:invalid]],
            match: [:key, :_, [{:invalid_guard}]],
            count_match: [:key, :_, [{:invalid_guard}]],
            unregister_match: [:key, :_, [{:invalid_guard}]]
          ] do
        assert_raise ArgumentError, fn -> apply(Ragistry, operation, [name | args]) end
      end

      {:ok, after_calls, _} = :ra.member_overview(server)
      assert after_calls.last_applied == before.last_applied
      assert Process.whereis(elem(server, 0)) == replica
      assert Ragistry.lookup(name, :key) == [{self(), :value}]
    end)
  end

  test "the machine rejects malformed match queries and commands" do
    state = %{entries: %{key: [{self(), :value}]}, kind: :unique, meta: %{}}

    for {query, args} <- [
          query_select: [[:invalid]],
          query_count_select: [[:invalid]],
          query_match: [:key, :_, [{:invalid_guard}]],
          query_count_match: [:key, :_, [{:invalid_guard}]]
        ] do
      assert {:error, :invalid_match_spec} = apply(Ragistry.Machine, query, args ++ [state])
    end

    assert {^state, {:error, :invalid_match_spec}, _} =
             Ragistry.Machine.apply(
               %{index: 1},
               {:unregister_match, :key, :_, [{:invalid_guard}], self()},
               state
             )
  end
end
