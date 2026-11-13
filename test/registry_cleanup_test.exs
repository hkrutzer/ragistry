defmodule Ragistry.RegistryCleanupTest do
  use ExUnit.Case
  alias Ragistry.Test.RegistryScenario, as: Scenario

  test "unregister removes empty keys rather than retaining historical keys" do
    for mode <- [:unique, :duplicate] do
      Scenario.with_ragistry(mode, fn name ->
        for key <- 1..100 do
          assert :ok = Ragistry.register(name, key, :value)
          if mode == :duplicate, do: assert(:ok = Ragistry.register(name, key, :second))
          assert :ok = Ragistry.unregister(name, key)
        end

        assert entries(name) == %{}
        assert Ragistry.count(name) == 0
        assert :ok = Ragistry.unregister(name, :missing)
        assert entries(name) == %{}
      end)
    end
  end

  test "process death drops empty keys but retains other owners' entries" do
    for mode <- [:unique, :duplicate] do
      Scenario.with_ragistry(mode, fn name ->
        Scenario.with_workers([:alice, :bob], fn workers ->
          Scenario.call(workers.alice, fn ->
            for key <- 1..100, do: Ragistry.register(name, key, :value)
            if mode == :duplicate, do: Ragistry.register(name, :shared, :alice)
          end)

          :ok = Scenario.call(workers.bob, fn -> Ragistry.register(name, :shared, :bob) end)
          Scenario.stop_worker(workers.alice, :kill)

          Scenario.assert_eventually(fn ->
            assert entries(name) == %{shared: [{workers.bob, :bob}]}
          end)
        end)
      end)
    end
  end

  test "unregister retains a duplicate key until its last owner unregisters" do
    Scenario.with_ragistry(:duplicate, fn name ->
      Scenario.with_workers([:alice, :bob], fn workers ->
        for {owner, pid} <- workers do
          :ok = Scenario.call(pid, fn -> Ragistry.register(name, :shared, owner) end)
        end

        :ok = Scenario.call(workers.alice, fn -> Ragistry.unregister(name, :shared) end)
        assert entries(name) == %{shared: [{workers.bob, :bob}]}
        :ok = Scenario.call(workers.bob, fn -> Ragistry.unregister(name, :shared) end)
        assert entries(name) == %{}
      end)
    end)
  end

  defp entries(name) do
    {:ok, {_, entries}, _} = :ra.local_query(Ragistry.Server.id(name), & &1.entries)
    entries
  end
end
