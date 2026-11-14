defmodule Ragistry.RegistryViaPropTest do
  use ExUnit.Case
  use ExUnitProperties
  alias Ragistry.Test.RegistryScenario, as: Scenario

  test "unregister_name supports both via tuple forms" do
    Scenario.with_ragistry(:unique, fn registry ->
      for via <- [{registry, :key}, {registry, :key, :value}] do
        assert :yes = Ragistry.register_name(via, self())
        assert :ok = Ragistry.unregister_name(via)
        assert :undefined = Ragistry.whereis_name(via)
      end
    end)
  end

  property "via names support calls, casts, conflicts, shutdown and reuse" do
    operation = tuple({member_of([:cast, :update, :get]), integer()})

    check all(
            initial <- integer(),
            metadata <- one_of([integer(), constant(nil)]),
            with_metadata <- boolean(),
            operations <- list_of(operation, max_length: 20),
            max_runs: 30
          ) do
      Scenario.with_registries(:unique, fn reference, subject ->
        for {module, registry} <- [{Registry, reference}, {Ragistry, subject}] do
          tuple = if with_metadata, do: {registry, :agent, metadata}, else: {registry, :agent}
          name = {:via, module, tuple}
          {:ok, pid} = Agent.start(fn -> initial end, name: name)

          try do
            assert module.whereis_name(tuple) == pid
            assert module.lookup(registry, :agent) == [{pid, if(with_metadata, do: metadata)}]

            assert {:error, {:already_started, ^pid}} =
                     Agent.start(fn -> :conflict end, name: name)

            Enum.reduce(operations, initial, fn {operation, amount}, expected ->
              next =
                case operation do
                  :cast ->
                    Agent.cast(name, &(&1 + amount))
                    expected + amount

                  :update ->
                    Agent.update(name, &(&1 + amount))
                    expected + amount

                  :get ->
                    expected
                end

              # A call from the same sender also acts as a barrier for casts.
              assert Agent.get(name, & &1) == next
              next
            end)

            Agent.stop(name)

            Scenario.assert_eventually(fn ->
              assert module.whereis_name(tuple) == :undefined
              assert module.lookup(registry, :agent) == []
            end)

            assert_raise ArgumentError, fn -> module.send(tuple, :missing) end

            {:ok, replacement} = Agent.start(fn -> :reused end, name: name)

            try do
              assert replacement != pid
              assert Agent.get(name, & &1) == :reused
            after
              Agent.stop(replacement)
            end
          after
            if Process.alive?(pid), do: Agent.stop(pid)
          end
        end
      end)
    end
  end
end
