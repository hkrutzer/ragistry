defmodule Ragistry.Test.ClusterScenario do
  @moduledoc false
  import ExUnit.Assertions

  def start_node(cluster) do
    node = ExUnitCluster.start_node(cluster)

    app =
      {:application, :ragistry_test,
       vsn: ~c"0.1.0",
       modules: [Ragistry.TestApplication],
       registered: [Ragistry.TestSupervisor],
       applications: [:kernel, :stdlib, :elixir, :ragistry],
       mod: {Ragistry.TestApplication, []}}

    assert :ok = ExUnitCluster.call(cluster, node, :application, :load, [app])

    assert {:ok, _} =
             ExUnitCluster.call(cluster, node, Application, :ensure_all_started, [:ragistry_test])

    node
  end

  def start_registry(cluster, node, opts) do
    opts = Keyword.put_new(opts, :keys, :unique)

    ExUnitCluster.call(
      cluster,
      node,
      Supervisor,
      :start_child,
      [Ragistry.TestSupervisor, {Ragistry, opts}],
      40_000
    )
  end
end
