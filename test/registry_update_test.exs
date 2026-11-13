defmodule Ragistry.RegistryUpdateTest do
  use ExUnit.Case
  alias Ragistry.Test.RegistryScenario, as: Scenario

  test "update callbacks run once in the registrant's process" do
    Scenario.with_ragistry(:unique, fn name ->
      owner = self()
      Process.put(:update_context, :caller)
      assert :ok = Ragistry.register(name, :key, :old)

      assert {{^owner, :caller}, :old} =
               Ragistry.update_value(name, :key, fn :old ->
                 send(owner, :callback_called)
                 {self(), Process.get(:update_context)}
               end)

      assert_received :callback_called
      refute_received :callback_called
    end)
  end

  test "an update cannot overwrite a registration changed by its callback" do
    Scenario.with_ragistry(:unique, fn name ->
      assert :ok = Ragistry.register(name, :key, :old)

      assert :error =
               Ragistry.update_value(name, :key, fn _ ->
                 :ok = Ragistry.unregister(name, :key)
                 :ok = Ragistry.register(name, :key, :replacement)
                 :stale
               end)

      assert Ragistry.lookup(name, :key) == [{self(), :replacement}]
    end)
  end
end
