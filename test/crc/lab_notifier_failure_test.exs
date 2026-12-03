defmodule CRC.LabNotifierFailureTest do
  # async: false — swaps the global mailer adapter, which other tests must not see.
  use CRC.DataCase, async: false

  import CRC.E2EFixtures, only: [create_user: 1, create_customer: 1]

  alias CRC.Lab

  defmodule BrokenAdapter do
    use Swoosh.Adapter
    def deliver(_email, _config), do: {:error, :boom}
  end

  test "a failing mailer never breaks creating or moving an order" do
    Process.put(:lab_notifications, :sync)
    Application.put_env(:crc, CRC.Mailer, adapter: BrokenAdapter)
    on_exit(fn -> Application.put_env(:crc, CRC.Mailer, adapter: Swoosh.Adapters.Test) end)

    staff = create_user(%{role: "empleado", stations: ["sala"]})
    lab = create_user(%{role: "lab", stations: []})
    customer = create_customer(%{email: "x@test.local"})
    service = Enum.find(Lab.list_services(), &(&1.name == "Revelado"))

    assert {:ok, o} =
             Lab.create_order(staff, %{"customer_id" => customer.id}, [
               %{"format" => "35mm", "service_id" => service.id}
             ])

    assert {:ok, o} = Lab.transition(o, "recogido", lab)
    assert Lab.get_order!(o.id).status == "recogido"
    # nothing was marked as emailed
    assert Enum.all?(Lab.get_order!(o.id).events, &is_nil(&1.emailed_at))
  end
end
