defmodule CRCWeb.Waiter.OrderLive do
  @moduledoc "Order-taking LiveView per customer account. Allows adding, editing, and sending a comanda to cocina/barra."

  use CRCWeb, :live_view

  alias CRC.Orders
  alias CRC.Catalog
  alias CRC.CRM
  alias CRCWeb.Waiter.CustomerSearchComponent

  @tick_interval 30_000
  # Items with this many or fewer portions remaining show a low-stock warning badge
  @low_stock_threshold 5
  @overdue_secs 15 * 60

  @impl true
  def mount(%{"id" => order_id}, _session, socket) do
    if connected?(socket) do
      Phoenix.PubSub.subscribe(CRC.PubSub, "orders")
      Phoenix.PubSub.subscribe(CRC.PubSub, "menu_stock")
      Process.send_after(self(), :tick, @tick_interval)
    end

    order = Orders.get_order!(order_id)
    categories = Catalog.list_categories()
    packages = Catalog.list_packages_for_order(order)

    socket =
      socket
      |> assign(:page_title, order.customer_name)
      |> assign(:order, order)
      |> assign(:categories, categories)
      |> assign(:packages, packages)
      |> assign(:selected_category_id, nil)
      |> assign(:menu_tab, :menu)
      # Phone only (< lg): which panel is on screen. Open on the comanda when it already has dishes.
      |> assign(:mobile_view, if(dish_count(order) > 0, do: :comanda, else: :menu))
      |> assign(:menu_items, [])
      |> assign(:selected_menu_item, nil)
      |> assign(:extras, [])
      # Carries notices from the floor map, e.g. "Otro mesero ya abrió la Mesa N."
      |> assign(:flash_msg, info_flash_msg(socket))
      |> assign(:nav_open, false)
      |> assign(:payment_step, false)
      |> assign(:payment_method, nil)
      |> assign(:amount_paid_input, "")
      |> assign(:change_due, nil)
      |> assign(:split_count, nil)
      |> assign(:split_input, "")
      # 0 = "Sin descuento" (pre-selected). A nil here would leave the
      # "Confirmar cobro" button disabled with no visible reason.
      |> assign(:discount_pct, 0)
      |> assign(:discounts, [])
      |> assign(:discounting_item_id, nil)
      |> assign(:expanded_item_id, nil)
      |> assign(:cancelling_item, nil)
      |> assign(:now, DateTime.utc_now())
      |> assign(:low_stock_threshold, @low_stock_threshold)
      |> assign(:seen_ready_ids, ready_item_ids(order))
      |> assign(:bill_modal, false)
      |> assign(:menu_search, "")
      |> assign(:search_results, nil)
      |> assign(:menu_step, :categories)
      |> assign(:customer_panel, false)
      |> assign(:customer_summary, load_customer_summary(order))
      |> assign(:change_table_modal, false)
      |> assign(:available_tables, [])

    {:ok, socket}
  rescue
    Ecto.NoResultsError ->
      {:ok,
       socket
       |> put_flash(:error, "Cuenta no encontrada.")
       |> redirect(to: "/mesa")}
  end

  # ---------------------------------------------------------------------------
  # Loyalty customer association
  # ---------------------------------------------------------------------------

  defp info_flash_msg(socket) do
    case Phoenix.Flash.get(socket.assigns.flash, :info) do
      nil -> nil
      msg -> {:info, msg}
    end
  end

  defp load_customer_summary(%{customer_id: nil}), do: nil
  defp load_customer_summary(%{customer_id: id}), do: CRM.customer_counter_summary(id)

  @impl true
  def handle_info({:customer_selected, customer}, socket) do
    case Orders.update_order(socket.assigns.order, %{customer_id: customer.id}) do
      {:ok, _} ->
        order = Orders.get_order!(socket.assigns.order.id)

        {:noreply,
         socket
         |> assign(:order, order)
         |> assign(:customer_summary, load_customer_summary(order))
         |> assign(:packages, Catalog.list_packages_for_order(order))
         |> assign(:customer_panel, false)
         |> assign(:flash_msg, {:success, "Cliente asociado: #{customer.name}"})}

      {:error, _} ->
        {:noreply, assign(socket, :flash_msg, {:error, "No se pudo asociar el cliente."})}
    end
  end

  # ---------------------------------------------------------------------------
  # PubSub
  # ---------------------------------------------------------------------------

  @impl true
  def handle_info({:order_updated, order_id}, socket) do
    # Coalesce a burst of broadcasts into a single reload
    order_ids = [order_id | Orders.drain_order_updates()]
    own_id = socket.assigns.order.id

    if own_id in order_ids do
      new_order = Orders.get_order!(own_id)
      new_ids = ready_item_ids(new_order)
      new_ready? = not MapSet.subset?(new_ids, socket.assigns.seen_ready_ids)

      socket =
        socket
        |> assign(:order, new_order)
        |> assign(:customer_summary, load_customer_summary(new_order))
        |> assign(:seen_ready_ids, new_ids)

      socket =
        if new_ready?, do: push_event(socket, "play_sound", %{type: "item_ready"}), else: socket

      {:noreply, socket}
    else
      {:noreply, socket}
    end
  end

  def handle_info(:tick, socket) do
    Process.send_after(self(), :tick, @tick_interval)
    {:noreply, assign(socket, :now, DateTime.utc_now())}
  end

  def handle_info(:stock_updated, socket) do
    # A comanda was sent somewhere — reload menu with updated availability
    socket =
      if socket.assigns.selected_category_id do
        items =
          Catalog.list_menu_items_for_category_with_stock(socket.assigns.selected_category_id)

        assign(socket, :menu_items, items)
      else
        socket
      end

    # Also refresh extras if a menu item is currently selected
    socket =
      if socket.assigns.selected_menu_item do
        mi = socket.assigns.selected_menu_item
        extras = Catalog.list_extras_for_waiter(mi.id)
        assign(socket, :extras, extras)
      else
        socket
      end

    {:noreply, socket}
  end

  # ---------------------------------------------------------------------------
  # Events
  # ---------------------------------------------------------------------------

  @impl true
  def handle_event("toggle_nav", _params, socket) do
    {:noreply, assign(socket, :nav_open, !socket.assigns.nav_open)}
  end

  def handle_event("toggle_customer_panel", _params, socket) do
    {:noreply, assign(socket, :customer_panel, !socket.assigns.customer_panel)}
  end

  def handle_event("remove_customer", _params, socket) do
    case Orders.update_order(socket.assigns.order, %{customer_id: nil}) do
      {:ok, _} ->
        order = Orders.get_order!(socket.assigns.order.id)

        {:noreply,
         socket
         |> assign(:order, order)
         |> assign(:customer_summary, nil)
         |> assign(:packages, Catalog.list_packages_for_order(order))
         |> assign(:flash_msg, {:success, "Cliente quitado de la comanda."})}

      {:error, _} ->
        {:noreply, assign(socket, :flash_msg, {:error, "No se pudo quitar el cliente."})}
    end
  end

  def handle_event("apply_reward", %{"redemption_id" => id}, socket) do
    redemption = CRM.get_redemption!(id)

    case CRM.redeem_reward(redemption, socket.assigns.order, socket.assigns.current_user.id) do
      {:ok, _} ->
        {:noreply,
         reload_order_and_summary(socket, {:success, "Recompensa aplicada a la comanda."})}

      {:error, :not_pending} ->
        {:noreply, assign(socket, :flash_msg, {:error, "Esa recompensa ya fue usada."})}

      {:error, _} ->
        {:noreply, assign(socket, :flash_msg, {:error, "No se pudo aplicar la recompensa."})}
    end
  end

  def handle_event("grant_birthday", _params, socket) do
    summary = socket.assigns.customer_summary

    with %{customer: customer} <- summary,
         {:ok, %{} = redemption} <- CRM.grant_birthday_reward(customer),
         {:ok, _} <-
           CRM.redeem_reward(redemption, socket.assigns.order, socket.assigns.current_user.id) do
      {:noreply,
       reload_order_and_summary(socket, {:success, "Beneficio de cumpleaños aplicado."})}
    else
      {:ok, :already_granted} ->
        {:noreply,
         assign(socket, :flash_msg, {:error, "El beneficio de cumpleaños ya se otorgó este año."})}

      _ ->
        {:noreply,
         assign(socket, :flash_msg, {:error, "No se pudo dar el beneficio de cumpleaños."})}
    end
  end

  def handle_event("remove_reward", %{"redemption_id" => id}, socket) do
    redemption = CRM.get_redemption!(id)

    case CRM.unredeem_reward(redemption) do
      {:ok, _} ->
        {:noreply, reload_order_and_summary(socket, {:success, "Recompensa quitada."})}

      _ ->
        {:noreply, assign(socket, :flash_msg, {:error, "No se pudo quitar la recompensa."})}
    end
  end

  def handle_event("close_nav", _params, socket) do
    {:noreply, assign(socket, :nav_open, false)}
  end

  # Generates a bill token (if not yet set) and opens the bill modal.
  def handle_event("generate_bill", _params, socket) do
    order = socket.assigns.order

    if order.bill_token do
      {:noreply, assign(socket, :bill_modal, true)}
    else
      case Orders.generate_bill_token(order) do
        {:ok, _} ->
          {:noreply,
           socket
           |> assign(:order, Orders.get_order!(order.id))
           |> assign(:bill_modal, true)}

        {:error, _} ->
          {:noreply, put_flash(socket, :error, "No se pudo generar la cuenta.")}
      end
    end
  end

  def handle_event("close_bill_modal", _params, socket) do
    {:noreply, assign(socket, :bill_modal, false)}
  end

  # Cross-category menu search — triggers on every keystroke (debounced in template).
  def handle_event("search_menu", %{"query" => q}, socket) do
    q = String.trim(q)

    if q == "" do
      {:noreply, socket |> assign(:menu_search, "") |> assign(:search_results, nil)}
    else
      results = Catalog.search_menu_items(q)
      {:noreply, socket |> assign(:menu_search, q) |> assign(:search_results, results)}
    end
  end

  def handle_event("clear_menu_search", _params, socket) do
    {:noreply, socket |> assign(:menu_search, "") |> assign(:search_results, nil)}
  end

  def handle_event("select_menu_tab", %{"tab" => tab}, socket) do
    {:noreply,
     socket
     |> assign(:menu_tab, String.to_existing_atom(tab))
     |> assign(:menu_step, :categories)
     |> assign(:selected_category_id, nil)
     |> assign(:menu_items, [])}
  end

  def handle_event("select_category", %{"id" => id}, socket) do
    category_id = String.to_integer(id)
    menu_items = Catalog.list_menu_items_for_category_with_stock(category_id)

    {:noreply,
     socket
     |> assign(:selected_category_id, category_id)
     |> assign(:menu_items, menu_items)
     |> assign(:menu_step, :items)
     |> assign(:selected_menu_item, nil)
     |> assign(:extras, [])}
  end

  def handle_event("back_to_categories", _params, socket) do
    {:noreply,
     socket
     |> assign(:menu_step, :categories)
     |> assign(:selected_category_id, nil)
     |> assign(:menu_items, [])}
  end

  def handle_event("add_package", %{"package_id" => package_id_str}, socket) do
    package_id = String.to_integer(package_id_str)
    order = socket.assigns.order
    package = Enum.find(socket.assigns.packages, &(&1.id == package_id))

    wrong_customer? =
      package && personal_package?(package) && package.customer_id != order.customer_id

    if wrong_customer? do
      {:noreply, assign(socket, :flash_msg, {:error, "Ese paquete es personal de otro cliente."})}
    else
      case Orders.add_package(%{order_id: order.id, package_id: package_id}) do
        {:ok, _} ->
          {:noreply,
           socket
           |> assign(:order, Orders.get_order!(order.id))
           |> assign(:flash_msg, {:success, "Paquete agregado"})}

        {:error, :package_not_found} ->
          {:noreply, assign(socket, :flash_msg, {:error, "Paquete no encontrado"})}

        {:error, :package_inactive} ->
          {:noreply, assign(socket, :flash_msg, {:error, "Paquete no disponible"})}

        {:error, _} ->
          {:noreply, assign(socket, :flash_msg, {:error, "No se pudo agregar el paquete"})}
      end
    end
  end

  def handle_event("clear_extras", _params, socket) do
    {:noreply, socket |> assign(:selected_menu_item, nil) |> assign(:extras, [])}
  end

  def handle_event("select_menu_item_extras", %{"id" => id}, socket) do
    menu_item_id = String.to_integer(id)

    # Try the already-loaded category list first; fall back to a DB fetch so
    # that the extras button on order item rows works regardless of which
    # category is currently visible in the catalog panel.
    menu_item =
      socket.assigns.menu_items
      |> Enum.find_value(fn {mi, _in_stock?} -> if mi.id == menu_item_id, do: mi end)
      |> then(fn
        nil -> Catalog.get_menu_item(menu_item_id)
        mi -> mi
      end)

    if menu_item do
      extras = Catalog.list_extras_for_waiter(menu_item.id)

      {:noreply,
       socket
       |> assign(:selected_menu_item, menu_item)
       |> assign(:extras, extras)}
    else
      {:noreply, socket}
    end
  end

  # Repeat an existing order item — adds a new pending unit of the same menu item.
  # Merges with an existing pending item if one exists, otherwise creates a new one.
  def handle_event("repeat_item", %{"menu_item_id" => menu_item_id_str}, socket) do
    menu_item_id = String.to_integer(menu_item_id_str)
    order = socket.assigns.order

    existing_pending =
      Enum.find(order.order_items, fn oi ->
        oi.menu_item_id == menu_item_id and oi.status == "pending"
      end)

    result =
      if existing_pending do
        Orders.update_item(existing_pending, %{quantity: existing_pending.quantity + 1})
      else
        Orders.add_item(%{order_id: order.id, menu_item_id: menu_item_id, quantity: 1})
      end

    case result do
      {:ok, _} ->
        {:noreply,
         socket
         |> assign(:order, Orders.get_order!(order.id))
         |> assign(:flash_msg, {:success, "Artículo repetido"})}

      {:error, _} ->
        {:noreply, assign(socket, :flash_msg, {:error, "No se pudo repetir el artículo"})}
    end
  end

  def handle_event("add_item", %{"menu_item_id" => menu_item_id_str}, socket) do
    menu_item_id = String.to_integer(menu_item_id_str)
    order = socket.assigns.order

    # Only merge with an existing *pending* item — sent/ready items are already in the kitchen
    existing_pending =
      Enum.find(order.order_items, fn oi ->
        oi.menu_item_id == menu_item_id and oi.status == "pending"
      end)

    result =
      if existing_pending do
        Orders.update_item(existing_pending, %{quantity: existing_pending.quantity + 1})
      else
        Orders.add_item(%{
          order_id: order.id,
          menu_item_id: menu_item_id,
          quantity: 1
        })
      end

    case result do
      {:ok, _} ->
        {:noreply,
         socket
         |> assign(:order, Orders.get_order!(order.id))
         |> assign(:flash_msg, {:success, "Artículo agregado"})}

      {:error, _} ->
        {:noreply, assign(socket, :flash_msg, {:error, "No se pudo agregar el artículo"})}
    end
  end

  def handle_event(
        "add_extra",
        %{"product_id" => product_id_str, "portion_qty" => portion_qty_str} = params,
        socket
      ) do
    product_id = String.to_integer(product_id_str)
    portion_qty = Decimal.new(portion_qty_str)
    order = socket.assigns.order
    # Capture which dish this extra belongs to so cocina/barra knows where it goes
    for_menu_item_id = socket.assigns[:selected_menu_item] && socket.assigns.selected_menu_item.id

    # Customer-facing price for this extra: sale_price × portion_qty (nil or 0 = no charge)
    unit_price =
      case Map.get(params, "sale_price") do
        nil ->
          nil

        "0" ->
          nil

        str ->
          d = Decimal.new(str)

          if Decimal.compare(d, Decimal.new(0)) == :gt,
            do: Decimal.mult(d, portion_qty) |> Decimal.round(2),
            else: nil
      end

    # Merge only if same product, same parent dish, and still pending
    existing_pending =
      Enum.find(order.order_items, fn oi ->
        oi.product_id == product_id and
          oi.status == "pending" and
          oi.for_menu_item_id == for_menu_item_id
      end)

    result =
      if existing_pending do
        Orders.update_item(existing_pending, %{quantity: existing_pending.quantity + 1})
      else
        Orders.add_item(%{
          order_id: order.id,
          product_id: product_id,
          portion_quantity: portion_qty,
          unit_price: unit_price,
          quantity: 1,
          for_menu_item_id: for_menu_item_id
        })
      end

    case result do
      {:ok, _} ->
        {:noreply,
         socket
         |> assign(:order, Orders.get_order!(order.id))
         |> assign(:flash_msg, {:success, "Extra agregado"})}

      {:error, _} ->
        {:noreply, assign(socket, :flash_msg, {:error, "No se pudo agregar el extra"})}
    end
  end

  @doc """
  Toggles an ingredient exclusion on a pending order item.
  Only allowed while the item is still pending (before send_to_kitchen).
  """
  def handle_event(
        "toggle_exclusion",
        %{"order_item_id" => oi_id_str, "product_id" => prod_id_str},
        socket
      ) do
    order_item_id = String.to_integer(oi_id_str)
    product_id = String.to_integer(prod_id_str)
    order = socket.assigns.order

    # Guard: only pending items may be modified
    item = Enum.find(order.order_items, &(&1.id == order_item_id))

    if item && item.status == "pending" do
      case Orders.toggle_exclusion(order_item_id, product_id) do
        {:ok, _} ->
          {:noreply, assign(socket, :order, Orders.get_order!(order.id))}

        {:error, _} ->
          {:noreply, socket}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_event(
        "select_variant",
        %{"menu_item_id" => mi_id, "variant_id" => v_id, "product_id" => p_id},
        socket
      ) do
    menu_item_id = String.to_integer(mi_id)
    variant_id = String.to_integer(v_id)
    product_id = String.to_integer(p_id)
    order = socket.assigns.order

    # Find any existing variant selection for this ingredient + dish combination
    existing = find_selected_variant(order.order_items, menu_item_id, product_id)

    # Remove the old selection (if any)
    if existing, do: Orders.remove_item(existing.id)

    # Toggle: clicking the already-selected variant deselects it
    already_selected? = existing && existing.variant_id == variant_id

    unless already_selected? do
      variant = CRC.Inventory.get_variant!(variant_id)

      Orders.add_item(%{
        order_id: order.id,
        variant_id: variant_id,
        for_menu_item_id: menu_item_id,
        unit_price: variant.extra_charge,
        quantity: 1
      })
    end

    {:noreply, assign(socket, :order, Orders.get_order!(order.id))}
  end

  def handle_event("set_item_note", %{"item_id" => id, "note" => note}, socket) do
    order_item_id = String.to_integer(id)
    order = socket.assigns.order

    item = Enum.find(order.order_items, &(&1.id == order_item_id))

    if item && item.status == "pending" do
      case Orders.set_item_notes(order_item_id, note) do
        {:ok, _} ->
          {:noreply, assign(socket, :order, Orders.get_order!(order.id))}

        {:error, _} ->
          {:noreply, socket}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_event("set_item_for_person", %{"item_id" => id, "for_person" => for_person}, socket) do
    order_item_id = String.to_integer(id)
    order = socket.assigns.order
    item = Enum.find(order.order_items, &(&1.id == order_item_id))

    if item && item.status == "pending" do
      case Orders.set_item_for_person(order_item_id, for_person) do
        {:ok, _} ->
          {:noreply, assign(socket, :order, Orders.get_order!(order.id))}

        {:error, _} ->
          {:noreply, socket}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_event("increment_item", %{"id" => id}, socket) do
    item = Enum.find(socket.assigns.order.order_items, &(to_string(&1.id) == id))

    if item && is_nil(item.loyalty_redemption_id) do
      # Check available stock before incrementing so the waiter gets immediate
      # feedback instead of a confusing error at send-to-kitchen time.
      max_qty = item_max_quantity(item)

      if max_qty != nil and item.quantity >= max_qty do
        {:noreply,
         assign(
           socket,
           :flash_msg,
           {:error,
            "Sin stock suficiente para agregar más «#{item_display_name(item)}». Solo quedan #{max_qty} porciones."}
         )}
      else
        case Orders.update_item(item, %{quantity: item.quantity + 1}) do
          {:ok, _} ->
            {:noreply, assign(socket, :order, Orders.get_order!(socket.assigns.order.id))}

          {:error, _} ->
            {:noreply, socket}
        end
      end
    else
      {:noreply, socket}
    end
  end

  def handle_event("decrement_item", %{"id" => id}, socket) do
    item = Enum.find(socket.assigns.order.order_items, &(to_string(&1.id) == id))

    if item && item.quantity > 1 && is_nil(item.loyalty_redemption_id) do
      case Orders.update_item(item, %{quantity: item.quantity - 1}) do
        {:ok, _} ->
          {:noreply, assign(socket, :order, Orders.get_order!(socket.assigns.order.id))}

        {:error, _} ->
          {:noreply, socket}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_event("set_mobile_view", %{"view" => view}, socket) when view in ~w(menu comanda) do
    {:noreply, assign(socket, :mobile_view, String.to_existing_atom(view))}
  end

  def handle_event("toggle_item_more", %{"id" => id}, socket) do
    id = String.to_integer(id)
    open = if socket.assigns.expanded_item_id == id, do: nil, else: id

    {:noreply,
     socket
     |> assign(:expanded_item_id, open)
     |> assign(:discounting_item_id, nil)}
  end

  def handle_event("toggle_item_discount", %{"id" => id}, socket) do
    id = String.to_integer(id)
    open = if socket.assigns.discounting_item_id == id, do: nil, else: id
    {:noreply, assign(socket, :discounting_item_id, open)}
  end

  def handle_event("set_item_discount", %{"item_id" => id, "pct" => pct_str}, socket) do
    pct =
      case Integer.parse(String.trim(pct_str)) do
        {n, ""} when n >= 0 and n <= 100 -> n
        _ -> nil
      end

    item = Enum.find(socket.assigns.order.order_items, &(to_string(&1.id) == id))

    cond do
      is_nil(pct) ->
        {:noreply,
         assign(socket, :flash_msg, {:error, "El descuento debe ser un número entre 0 y 100"})}

      is_nil(item) ->
        {:noreply, assign(socket, :flash_msg, {:error, "No se encontró el artículo"})}

      true ->
        case Orders.set_item_discount(item.id, pct) do
          {:ok, _} ->
            msg = if pct == 0, do: "Descuento quitado", else: "Descuento del #{pct}% aplicado"

            {:noreply,
             socket
             |> assign(:order, Orders.get_order!(socket.assigns.order.id))
             |> assign(:discounting_item_id, nil)
             |> assign(:flash_msg, {:success, msg})}

          {:error, _} ->
            {:noreply,
             assign(socket, :flash_msg, {:error, "No se pudo aplicar el descuento al artículo"})}
        end
    end
  end

  def handle_event("remove_item", %{"id" => id}, socket) do
    item = Enum.find(socket.assigns.order.order_items, &(to_string(&1.id) == id))

    cond do
      item && item.loyalty_redemption_id ->
        {:noreply,
         assign(
           socket,
           :flash_msg,
           {:error, "Usa «Quitar recompensa» en el recuadro del cliente."}
         )}

      match?({:ok, _}, Orders.remove_item(String.to_integer(id))) ->
        {:noreply,
         socket
         |> assign(:order, Orders.get_order!(socket.assigns.order.id))
         |> assign(:flash_msg, {:success, "Artículo eliminado"})}

      true ->
        {:noreply, assign(socket, :flash_msg, {:error, "No se pudo eliminar el artículo"})}
    end
  end

  def handle_event("request_cancel_item", %{"id" => id}, socket) do
    item = Enum.find(socket.assigns.order.order_items, &(to_string(&1.id) == id))
    {:noreply, assign(socket, :cancelling_item, item)}
  end

  def handle_event("dismiss_cancel", _params, socket) do
    {:noreply, assign(socket, :cancelling_item, nil)}
  end

  def handle_event("cancel_with_restore", _params, socket) do
    item = socket.assigns.cancelling_item

    case Orders.cancel_item(item, :not_prepared) do
      {:ok, _} ->
        {:noreply,
         socket
         |> assign(:cancelling_item, nil)
         |> assign(:order, Orders.get_order!(socket.assigns.order.id))
         |> assign(:flash_msg, {:success, "Artículo cancelado — stock restaurado"})}

      {:error, _} ->
        {:noreply, assign(socket, :flash_msg, {:error, "No se pudo cancelar el artículo"})}
    end
  end

  def handle_event("cancel_as_waste", _params, socket) do
    item = socket.assigns.cancelling_item

    case Orders.cancel_item(item, :waste) do
      {:ok, _} ->
        {:noreply,
         socket
         |> assign(:cancelling_item, nil)
         |> assign(:order, Orders.get_order!(socket.assigns.order.id))
         |> assign(:flash_msg, {:success, "Artículo marcado como desperdicio"})}

      {:error, _} ->
        {:noreply, assign(socket, :flash_msg, {:error, "No se pudo cancelar el artículo"})}
    end
  end

  def handle_event("mark_item_served", %{"id" => id}, socket) do
    item_id = String.to_integer(id)
    order = socket.assigns.order
    user_id = socket.assigns.current_user.id

    case Orders.mark_item_served(item_id, user_id) do
      {:ok, served_item} ->
        # If this is a menu item, auto-serve all linked extras regardless of status
        if served_item.menu_item_id do
          order.order_items
          |> Enum.filter(fn oi ->
            oi.for_menu_item_id == served_item.menu_item_id and
              oi.status not in ["served", "cancelled", "cancelled_waste"] and
              oi.id != served_item.id
          end)
          |> Enum.each(fn oi -> Orders.mark_item_served(oi.id, user_id) end)
        end

        {:noreply, assign(socket, :order, Orders.get_order!(order.id))}

      {:error, _} ->
        {:noreply, assign(socket, :flash_msg, {:error, "No se pudo marcar como servido"})}
    end
  end

  def handle_event("cancel_order", _params, socket) do
    order = socket.assigns.order

    with true <- order.order_items == [] and order.status == "open",
         :ok <- Orders.delete_empty_order(order.id) do
      {:noreply, redirect(socket, to: "/mesa")}
    else
      false ->
        {:noreply, socket}

      {:error, :not_empty_or_closed} ->
        {:noreply,
         assign(socket, :flash_msg, {:error, "La cuenta ya tiene productos, no se canceló"})}
    end
  end

  def handle_event("park_order", _params, socket) do
    order = socket.assigns.order

    if order.status == "closed" or not is_nil(order.parked_at) do
      {:noreply, socket}
    else
      case Orders.park_order(order, socket.assigns.current_user.id) do
        {:ok, _parked} ->
          {:noreply,
           socket
           |> put_flash(:info, "Cuenta en pausa. El cliente puede pagar después.")
           |> push_navigate(to: "/mesa")}

        {:error, _} ->
          {:noreply, assign(socket, :flash_msg, {:error, "No se pudo dejar la cuenta abierta"})}
      end
    end
  end

  def handle_event("unpark_order", _params, socket) do
    order = socket.assigns.order

    case Orders.unpark_order(order) do
      {:ok, _updated} ->
        {:noreply,
         socket
         |> assign(:order, Orders.get_order!(order.id))
         |> assign(:flash_msg, {:success, "Cuenta reactivada"})}

      {:error, _} ->
        {:noreply, assign(socket, :flash_msg, {:error, "No se pudo reactivar la cuenta"})}
    end
  end

  def handle_event("set_order_type", %{"type" => type}, socket)
      when type in ["dine_in", "takeout"] do
    order = socket.assigns.order

    case Orders.update_order(order, %{order_type: type}) do
      {:ok, _updated} ->
        updated = Orders.get_order!(order.id)
        Phoenix.PubSub.broadcast(CRC.PubSub, "orders", {:order_updated, order.id})
        {:noreply, assign(socket, :order, updated)}

      {:error, _} ->
        {:noreply,
         assign(socket, :flash_msg, {:error, "No se pudo actualizar el tipo de orden."})}
    end
  end

  def handle_event("open_change_table", _params, socket) do
    order = socket.assigns.order
    occupied_ids = Orders.active_orders_by_table() |> Map.keys() |> MapSet.new()

    available_tables =
      Orders.list_active_tables()
      |> Enum.reject(&(&1.id == order.table_id or MapSet.member?(occupied_ids, &1.id)))

    {:noreply,
     socket
     |> assign(:change_table_modal, true)
     |> assign(:available_tables, available_tables)}
  end

  def handle_event("close_change_table", _params, socket) do
    {:noreply, assign(socket, :change_table_modal, false)}
  end

  def handle_event("select_new_table", %{"id" => id}, socket) do
    order = socket.assigns.order
    new_table = Orders.get_table!(String.to_integer(id))

    case Orders.change_order_table(order, new_table) do
      {:ok, updated} ->
        {:noreply,
         socket
         |> assign(:order, Orders.get_order!(updated.id))
         |> assign(:change_table_modal, false)
         |> assign(:flash_msg, {:success, "Mesa cambiada a Mesa #{new_table.number}"})}

      {:error, %Ecto.Changeset{errors: [{:table_id, _} | _]}} ->
        {:noreply,
         assign(
           socket,
           :flash_msg,
           {:error, "La Mesa #{new_table.number} ya tiene una comanda abierta"}
         )}

      {:error, _} ->
        {:noreply, assign(socket, :flash_msg, {:error, "No se pudo cambiar de mesa"})}
    end
  end

  def handle_event("send_to_kitchen", _params, socket) do
    case Orders.send_to_kitchen(socket.assigns.order) do
      {:ok, updated_order} ->
        {:noreply,
         socket
         |> assign(:order, Orders.get_order!(updated_order.id))
         |> assign(:flash_msg, {:success, "Comanda enviada a cocina y barra"})}

      {:error, {:insufficient_stock, name}} ->
        {:noreply,
         socket
         |> assign(
           :flash_msg,
           {:error, "Sin stock suficiente de «#{name}». Otro mesero lo agotó al mismo tiempo."}
         )}

      {:error, _} ->
        {:noreply, assign(socket, :flash_msg, {:error, "No se pudo enviar la comanda"})}
    end
  end

  def handle_event("show_payment_step", _params, socket) do
    discounts = CRC.Settings.list_active_discounts()

    {:noreply,
     socket
     |> assign(:payment_step, true)
     |> assign(:discounts, discounts)
     |> assign(:discount_pct, 0)}
  end

  def handle_event("cancel_payment", _params, socket) do
    {:noreply,
     socket
     |> assign(:payment_step, false)
     |> assign(:payment_method, nil)
     |> assign(:amount_paid_input, "")
     |> assign(:change_due, nil)
     |> assign(:split_count, nil)
     |> assign(:split_input, "")
     |> assign(:discount_pct, 0)
     |> assign(:discounts, [])}
  end

  def handle_event("set_discount_pct", %{"pct" => pct_str}, socket) do
    pct = String.to_integer(pct_str)

    change_due =
      if socket.assigns.payment_method == "efectivo" && socket.assigns.amount_paid_input != "" do
        case Decimal.parse(socket.assigns.amount_paid_input) do
          {amount, ""} ->
            subtotal = Orders.calculate_order_total(socket.assigns.order)
            total = apply_discount_to_total(subtotal, pct)
            Decimal.sub(amount, total)

          _ ->
            nil
        end
      else
        nil
      end

    {:noreply, socket |> assign(:discount_pct, pct) |> assign(:change_due, change_due)}
  end

  def handle_event("update_split_input", %{"value" => value}, socket) do
    count =
      case Integer.parse(value) do
        {n, ""} when n >= 2 -> n
        _ -> nil
      end

    {:noreply,
     socket
     |> assign(:split_input, value)
     |> assign(:split_count, count)}
  end

  def handle_event("clear_split", _params, socket) do
    {:noreply, socket |> assign(:split_count, nil) |> assign(:split_input, "")}
  end

  def handle_event("set_payment_method", %{"method" => method}, socket) do
    {:noreply,
     socket
     |> assign(:payment_method, method)
     |> assign(:amount_paid_input, "")
     |> assign(:change_due, nil)}
  end

  def handle_event("update_amount_paid", %{"value" => value}, socket) do
    subtotal = Orders.calculate_order_total(socket.assigns.order)
    total = apply_discount_to_total(subtotal, socket.assigns.discount_pct || 0)

    change =
      case Decimal.parse(value) do
        {amount, ""} ->
          Decimal.sub(amount, total)

        _ ->
          nil
      end

    {:noreply,
     socket
     |> assign(:amount_paid_input, value)
     |> assign(:change_due, change)}
  end

  def handle_event("confirm_close_order", _params, socket) do
    order = socket.assigns.order
    method = socket.assigns.payment_method
    discount_pct = socket.assigns.discount_pct || 0

    amount_paid =
      if method == "efectivo" do
        case Decimal.parse(socket.assigns.amount_paid_input) do
          {d, ""} -> d
          _ -> nil
        end
      else
        nil
      end

    discount_id =
      if discount_pct > 0 do
        Enum.find_value(socket.assigns.discounts, fn d ->
          if d.percentage == discount_pct, do: d.id
        end)
      end

    case Orders.close_order(
           order,
           %{
             payment_method: method,
             amount_paid: amount_paid,
             discount_percentage: discount_pct,
             discount_id: discount_id
           },
           socket.assigns.current_user.id
         ) do
      {:ok, closed_order} ->
        # Pre-generate the bill token so the QR is ready whenever the waiter
        # needs to show it — but don't auto-open the modal; let them tap the button.
        closed_with_token =
          case Orders.generate_bill_token(closed_order) do
            {:ok, o} -> o
            _ -> closed_order
          end

        reloaded = Orders.get_order!(closed_with_token.id)

        {:noreply,
         socket
         |> assign(:order, reloaded)
         |> assign(:customer_summary, load_customer_summary(reloaded))
         |> assign(:payment_step, false)
         |> assign(:flash_msg, {:success, close_flash_message(socket.assigns, reloaded)})}

      {:error, :already_closed} ->
        reloaded = Orders.get_order!(order.id)

        {:noreply,
         socket
         |> assign(:order, reloaded)
         |> assign(:payment_step, false)
         |> assign(:flash_msg, {:error, "Esta cuenta ya fue cobrada desde otro dispositivo."})}

      {:error, changeset} ->
        msg =
          changeset.errors
          |> Enum.map_join(", ", fn {field, {msg, _}} -> "#{field}: #{msg}" end)

        {:noreply, assign(socket, :flash_msg, {:error, "Error al cerrar: #{msg}"})}
    end
  end

  # ---------------------------------------------------------------------------
  # Render
  # ---------------------------------------------------------------------------

  @impl true
  def render(assigns) do
    menu_item_ids_with_extras =
      assigns.order.order_items
      |> Enum.map(& &1.menu_item_id)
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()
      |> Catalog.menu_item_ids_with_extras()

    assigns = assign(assigns, :menu_item_ids_with_extras, menu_item_ids_with_extras)

    ~H"""
    <div id="sound-notifier" phx-hook="SoundNotifier" data-keep-connected class="hidden"></div>

    <div class="h-screen flex flex-col bg-base-200 overflow-hidden">
      <%!-- ── Encabezado fijo (no scrollea) ────────────────────────────────────── --%>
      <div class="shrink-0 max-w-6xl w-full mx-auto px-3 sm:px-4 pt-4 lg:pt-5 pb-3 space-y-3">
        <%!-- Header de la orden — reemplaza al navbar del sitio en esta pantalla --%>
        <div class="flex items-start gap-3 min-w-0">
          <a href="/mesa" class="btn btn-ghost btn-sm gap-1 shrink-0 mt-0.5">
            <.icon name="hero-arrow-left" class="size-4" /> Comandas
          </a>
          <div class="flex-1 min-w-0">
            <div class="flex items-center gap-2 min-w-0">
              <h1 class="text-xl font-bold text-base-content truncate min-w-0 flex-1">
                {@order.customer_name}
              </h1>
              <span class="shrink-0"><.order_status_badge status={@order.status} /></span>
            </div>
            <div class="flex items-center gap-1.5 mt-0.5 flex-wrap">
              <%= if @order.status != "closed" do %>
                <div class="join">
                  <button
                    class={[
                      "btn btn-xs btn-grow join-item gap-1",
                      if(@order.order_type == "dine_in",
                        do: "btn-primary",
                        else: "btn-ghost border border-base-300"
                      )
                    ]}
                    phx-click="set_order_type"
                    phx-value-type="dine_in"
                  >
                    <.icon name="hero-building-storefront" class="size-3" /> En el lugar
                  </button>
                  <button
                    class={[
                      "btn btn-xs btn-grow join-item gap-1",
                      if(@order.order_type == "takeout",
                        do: "btn-accent",
                        else: "btn-ghost border border-base-300"
                      )
                    ]}
                    phx-click="set_order_type"
                    phx-value-type="takeout"
                  >
                    <.icon name="hero-shopping-bag" class="size-3" /> Para llevar
                  </button>
                </div>
              <% else %>
                <%= if @order.order_type == "takeout" do %>
                  <span class="badge badge-xs badge-accent gap-1">
                    <.icon name="hero-shopping-bag" class="size-3" /> Para llevar
                  </span>
                <% end %>
              <% end %>
              <%= if @order.status != "closed" and @order.table_id do %>
                <button
                  class="btn btn-xs btn-outline btn-grow gap-1"
                  phx-click="open_change_table"
                  title="Mover esta comanda a otra mesa"
                >
                  <.icon name="hero-arrow-path-rounded-square" class="size-3" /> Cambiar mesa
                </button>
              <% end %>
              <%= if @order.is_group do %>
                <span class="badge badge-xs badge-ghost gap-1">
                  <.icon name="hero-user-group" class="size-3" /> Grupo
                </span>
              <% end %>
            </div>
          </div>
        </div>

        <%!-- ── Cliente de lealtad ──────────────────────────────────────────── --%>
        <.customer_row
          order={@order}
          summary={@customer_summary}
          panel_open={@customer_panel}
          current_user={@current_user}
        />

        <%!-- Flash — visible en ambos tabs --%>
        <%= if @flash_msg do %>
          <% {type, msg} = @flash_msg %>
          <div class={[
            "alert alert-sm",
            case type do
              :success -> "alert-success"
              :info -> "alert-info"
              _ -> "alert-error"
            end
          ]}>
            <span class="text-sm">{msg}</span>
          </div>
        <% end %>

        <%!-- Banners de estado --%>
        <%= if drinks_ready_food_pending?(@order) do %>
          <div class="alert alert-info py-2 flex items-center gap-2">
            <.icon name="hero-beaker" class="size-4 shrink-0" />
            <span class="text-sm font-medium">
              {count_ready_drinks(@order)} bebida(s) lista(s) en barra — ya puedes recogerlas
            </span>
          </div>
        <% end %>
        <%= if all_active_items_ready?(@order) and @order.status != "closed" do %>
          <div class="alert alert-success py-2 flex items-center gap-2">
            <.icon name="hero-check-circle" class="size-4 shrink-0" />
            <span class="text-sm font-medium">¡Todo listo! Sirve la comanda.</span>
          </div>
        <% end %>
      </div>

      <%!-- ── Grid principal — cada columna scrollea por separado ─────────────── --%>
      <div class="flex-1 min-h-0 max-w-6xl w-full mx-auto px-3 sm:px-4 pb-3 sm:pb-4 flex flex-col gap-3">
        <%!-- Teléfono / tablet vertical: una sola vista a la vez --%>
        <div
          role="tablist"
          class="lg:hidden shrink-0 grid grid-cols-2 gap-1 p-1 rounded-2xl bg-base-200"
        >
          <button
            role="tab"
            aria-selected={@mobile_view == :menu}
            class={[
              "btn min-h-12 h-12 rounded-xl border-0 shadow-none",
              if(@mobile_view == :menu,
                do: "btn-primary",
                else: "btn-ghost text-base-content/80"
              )
            ]}
            phx-click="set_mobile_view"
            phx-value-view="menu"
          >
            <.icon name="hero-squares-2x2" class="size-5" /> Menú
          </button>
          <button
            role="tab"
            aria-selected={@mobile_view == :comanda}
            class={[
              "btn min-h-12 h-12 rounded-xl border-0 shadow-none",
              if(@mobile_view == :comanda,
                do: "btn-primary",
                else: "btn-ghost text-base-content/80"
              )
            ]}
            phx-click="set_mobile_view"
            phx-value-view="comanda"
          >
            <.icon name="hero-clipboard-document-list" class="size-5" /> Comanda
            <span class={[
              "badge badge-sm font-bold",
              if(@mobile_view == :comanda, do: "badge-neutral", else: "badge-primary")
            ]}>
              {dish_count(@order)}
            </span>
          </button>
        </div>

        <div class="grid grid-cols-1 grid-rows-1 lg:grid-cols-2 gap-4 flex-1 min-h-0">
          <%!-- ── PANEL IZQUIERDO: Buscador de menú ───────────────────────────── --%>
          <div
            data-panel="menu"
            class={["h-full min-h-0", @mobile_view != :menu && "hidden lg:block"]}
          >
            <div class="bg-base-100 rounded-2xl border border-base-300 shadow-sm overflow-hidden flex flex-col h-full min-h-0">
              <%!-- Tabs: Menú / Paquetes (estático) --%>
              <div class="shrink-0 px-4 pt-3 pb-0 border-b border-base-300">
                <div class="flex flex-wrap gap-1">
                  <button
                    class={[
                      "btn btn-sm btn-grow",
                      if(@menu_tab == :menu, do: "btn-primary", else: "btn-ghost")
                    ]}
                    phx-click="select_menu_tab"
                    phx-value-tab="menu"
                  >
                    Menú
                  </button>
                  <button
                    class={[
                      "btn btn-sm btn-grow gap-1",
                      if(@menu_tab == :packages, do: "btn-primary", else: "btn-ghost")
                    ]}
                    phx-click="select_menu_tab"
                    phx-value-tab="packages"
                  >
                    <.icon name="hero-gift" class="size-3.5" /> Paquetes
                    <%= if @packages != [] do %>
                      <span class="badge badge-xs badge-grow">{length(@packages)}</span>
                    <% end %>
                  </button>
                </div>
              </div>

              <%= if @menu_tab == :menu do %>
                <%!-- Buscador (estático) --%>
                <form phx-change="search_menu" class="shrink-0 px-4 py-2.5 border-b border-base-200">
                  <div class="relative">
                    <.icon
                      name="hero-magnifying-glass"
                      class="absolute left-3 top-1/2 -translate-y-1/2 size-4 text-base-content/65 pointer-events-none"
                    />
                    <input
                      type="text"
                      name="query"
                      value={@menu_search}
                      placeholder="Buscar platillo o bebida…"
                      class="input input-sm input-bordered w-full pl-9 pr-8"
                      phx-debounce="200"
                      autocomplete="off"
                      disabled={locked?(@order)}
                    />
                    <%= if @menu_search != "" do %>
                      <button
                        aria-label="Cerrar"
                        type="button"
                        class="absolute right-2.5 top-1/2 -translate-y-1/2 text-base-content/65 hover:text-base-content"
                        phx-click="clear_menu_search"
                      >
                        <.icon name="hero-x-mark" class="size-4" />
                      </button>
                    <% end %>
                  </div>
                </form>
              <% end %>

              <div class="flex-1 min-h-0 overflow-y-auto">
                <%= if @menu_tab == :menu do %>
                  <%= if locked?(@order) do %>
                    <div class="py-14 text-center text-base-content/65 text-sm">
                      {if parked?(@order),
                        do: "Cuenta en pausa. Reactívala para agregar platillos.",
                        else: "Esta cuenta está cerrada."}
                    </div>
                  <% else %>
                    <%= if @search_results != nil do %>
                      <%!-- Resultados de búsqueda --%>
                      <div class="p-3">
                        <p class="text-xs text-base-content/65 mb-3 px-1">
                          <%= if @search_results == [] do %>
                            Sin resultados para "<span class="font-semibold">{@menu_search}</span>"
                          <% else %>
                            {length(@search_results)} resultado(s)
                          <% end %>
                        </p>
                        <div class="grid grid-cols-1 gap-2.5">
                          <%= for {menu_item, portions} <- @search_results do %>
                            <.menu_item_card
                              menu_item={menu_item}
                              portions={portions}
                              low_stock_threshold={@low_stock_threshold}
                            />
                          <% end %>
                        </div>
                      </div>
                    <% else %>
                      <%= if @menu_step == :categories do %>
                        <%!-- Paso 1: grid de categorías --%>
                        <div class="p-3">
                          <p class="text-xs text-base-content/70 font-medium px-1 mb-3">
                            ¿Qué sección?
                          </p>
                          <div class="grid grid-cols-1 gap-2.5">
                            <%= for category <- @categories do %>
                              <% has_items? = length(category.menu_items) > 0 %>
                              <button
                                class={[
                                  "rounded-xl border-2 p-4 flex items-center gap-3 text-left transition-all active:scale-95",
                                  if(has_items?,
                                    do:
                                      "bg-base-200/60 border-transparent hover:border-primary/40 hover:bg-primary/5 cursor-pointer",
                                    else:
                                      "bg-base-200/30 border-transparent opacity-40 cursor-not-allowed"
                                  )
                                ]}
                                phx-click="select_category"
                                phx-value-id={category.id}
                                disabled={not has_items?}
                              >
                                <span class="text-2xl leading-none shrink-0" aria-hidden="true">
                                  {category_icon(category.slug)}
                                </span>
                                <div class="flex flex-col items-start gap-1 min-w-0">
                                  <span class="text-sm font-bold text-base-content leading-tight">
                                    {category.name}
                                  </span>
                                  <span class="text-xs text-base-content/70">
                                    {length(category.menu_items)} platillo{if length(
                                                                                category.menu_items
                                                                              ) != 1,
                                                                              do: "s"}
                                  </span>
                                </div>
                              </button>
                            <% end %>
                          </div>
                        </div>
                      <% else %>
                        <%!-- Paso 2: platillos de la categoría seleccionada --%>
                        <% selected_cat = Enum.find(@categories, &(&1.id == @selected_category_id)) %>
                        <div class="flex items-center gap-2 px-4 py-2.5 border-b border-base-200">
                          <button
                            class="btn btn-xs btn-ghost gap-1 text-base-content/70"
                            phx-click="back_to_categories"
                          >
                            <.icon name="hero-arrow-left" class="size-3.5" /> Categorías
                          </button>
                          <%= if selected_cat do %>
                            <span class="text-base leading-none" aria-hidden="true">
                              {category_icon(selected_cat.slug)}
                            </span>
                            <span class="text-sm font-semibold text-base-content">
                              {selected_cat.name}
                            </span>
                          <% end %>
                        </div>
                        <div class="p-3">
                          <div class="grid grid-cols-1 gap-2.5">
                            <%= for {menu_item, portions} <- @menu_items do %>
                              <.menu_item_card
                                menu_item={menu_item}
                                portions={portions}
                                low_stock_threshold={@low_stock_threshold}
                              />
                            <% end %>
                            <%= if @menu_items == [] do %>
                              <p class="col-span-full text-center py-8 text-base-content/65 text-sm">
                                No hay artículos en esta categoría.
                              </p>
                            <% end %>
                          </div>
                          <div class="mt-4 pt-3 border-t border-base-200">
                            <button
                              class="btn btn-sm btn-ghost w-full gap-2 text-base-content/70"
                              phx-click="back_to_categories"
                            >
                              <.icon name="hero-squares-2x2" class="size-4" /> Ver otras categorías
                            </button>
                          </div>
                        </div>
                      <% end %>
                    <% end %>
                  <% end %>
                <% else %>
                  <%!-- Tab Paquetes --%>
                  <div class="p-4">
                    <%= if locked?(@order) do %>
                      <p class="text-center py-12 text-base-content/65 text-sm">
                        {if parked?(@order),
                          do: "Cuenta en pausa. Reactívala para agregar platillos.",
                          else: "Esta cuenta está cerrada."}
                      </p>
                    <% else %>
                      <%= if @packages == [] do %>
                        <p class="text-center py-12 text-base-content/65 text-sm">
                          No hay paquetes disponibles.
                        </p>
                      <% else %>
                        <div class="space-y-3">
                          <%= for package <- @packages do %>
                            <div class="rounded-xl border border-primary/20 bg-primary/5 p-3 flex items-start gap-3">
                              <div class="flex-1 min-w-0">
                                <p class="text-sm font-semibold">
                                  {package.name}
                                  <span
                                    :if={personal_package?(package)}
                                    class="badge badge-xs badge-accent ml-1"
                                  >
                                    ★ Personal
                                  </span>
                                </p>
                                <%= if package.description do %>
                                  <p class="text-xs text-base-content/70 mt-0.5">
                                    {package.description}
                                  </p>
                                <% end %>
                                <div class="flex flex-wrap gap-1 mt-2">
                                  <%= for pi <- package.package_items do %>
                                    <span class="badge badge-xs badge-ghost">
                                      <%= if pi.quantity > 1 do %>
                                        {pi.quantity}×
                                      <% end %>
                                      {pi.menu_item.name}
                                    </span>
                                  <% end %>
                                </div>
                              </div>
                              <div class="flex flex-col items-end gap-2 shrink-0">
                                <span class="text-base font-bold text-primary">
                                  ${format_price(package.price)}
                                </span>
                                <button
                                  class="btn btn-xs btn-primary"
                                  phx-click="add_package"
                                  phx-value-package_id={package.id}
                                >
                                  <.icon name="hero-plus" class="size-3" /> Agregar
                                </button>
                              </div>
                            </div>
                          <% end %>
                        </div>
                      <% end %>
                    <% end %>
                  </div>
                <% end %>
              </div>
            </div>
          </div>

          <%!-- ── PANEL DERECHO: Comanda ──────────────────────────────────── --%>
          <div
            data-panel="comanda"
            class={["h-full min-h-0", @mobile_view != :comanda && "hidden lg:block"]}
          >
            <div class="bg-base-100 rounded-2xl border border-base-300 shadow-sm overflow-hidden flex flex-col h-full min-h-0">
              <%!-- Encabezado de comanda (estático) --%>
              <div class="shrink-0 px-4 py-3 border-b border-base-300 flex items-center justify-between gap-2">
                <h2 class="font-semibold text-base-content">Comanda</h2>
                <div class="flex items-center gap-1.5 flex-wrap justify-end">
                  <% p_count = Enum.count(@order.order_items, &(&1.status == "pending")) %>
                  <% s_count = Enum.count(@order.order_items, &(&1.status == "sent")) %>
                  <% r_count = Enum.count(@order.order_items, &(&1.status == "ready")) %>
                  <%= if p_count > 0 do %>
                    <span class="badge badge-xs badge-warning badge-grow">
                      {p_count} pendiente{if p_count > 1, do: "s"}
                    </span>
                  <% end %>
                  <%= if s_count > 0 do %>
                    <span class="badge badge-xs badge-info badge-grow">{s_count} en cocina</span>
                  <% end %>
                  <%= if r_count > 0 do %>
                    <span class="badge badge-xs badge-success badge-grow motion-safe:animate-pulse">
                      {r_count} ✓ listo{if r_count > 1, do: "s"}
                    </span>
                  <% end %>
                </div>
              </div>

              <div class="flex-1 min-h-0 overflow-y-auto">
                <%!-- Diálogo de cancelación --%>
                <%= if @cancelling_item do %>
                  <% ci = @cancelling_item %>
                  <div class="mx-4 mt-3 mb-1 rounded-xl border border-error/40 bg-error/5 p-4 space-y-3">
                    <p class="text-sm font-semibold">
                      Cancelar: {if ci.product_id,
                        do: "Extra — #{ci.product.name}",
                        else: ci.menu_item.name}
                    </p>
                    <p class="text-xs text-base-content/70">¿Este artículo ya fue preparado?</p>
                    <div class="flex flex-col gap-2">
                      <button class="btn btn-sm btn-error w-full" phx-click="cancel_as_waste">
                        <.icon name="hero-fire" class="size-4" /> Sí — ya fue preparado (desperdicio)
                      </button>
                      <button class="btn btn-sm btn-outline w-full" phx-click="cancel_with_restore">
                        <.icon name="hero-arrow-uturn-left" class="size-4" /> No — restaurar stock
                      </button>
                      <button
                        class="btn btn-sm btn-ghost w-full text-base-content/70"
                        phx-click="dismiss_cancel"
                      >
                        Mantener artículo
                      </button>
                    </div>
                  </div>
                <% end %>

                <%!-- Lista de artículos --%>
                <% used_persons =
                  @order.order_items
                  |> Enum.map(& &1.for_person)
                  |> Enum.reject(&(is_nil(&1) or &1 == ""))
                  |> Enum.uniq() %>

                <div class="divide-y divide-base-200">
                  <%= if @order.order_items == [] do %>
                    <div class="py-14 text-center text-base-content/65">
                      <.icon
                        name="hero-clipboard-document-list"
                        class="size-10 mx-auto mb-2 opacity-25"
                      />
                      <p class="text-sm font-medium">La comanda está vacía</p>
                      <p class="text-xs mt-1 opacity-70">Agrega artículos desde el menú</p>
                    </div>
                  <% else %>
                    <%= for item <- sort_items_for_display(@order.order_items) do %>
                      <% cancelled? = item.status in ["cancelled", "cancelled_waste"] %>
                      <% served? = item.status == "served" %>
                      <% overdue? = item_overdue?(item, @now) %>
                      <div class={[
                        "px-4 py-3 border-l-4",
                        cond do
                          cancelled? -> "opacity-40 border-l-base-300"
                          served? -> "opacity-50 border-l-base-300 bg-base-200/30"
                          overdue? -> "bg-error/5 border-l-error"
                          item.status == "ready" -> "bg-success/5 border-l-success"
                          item.status == "sent" -> "bg-info/5 border-l-info"
                          item.status == "pending" -> "border-l-warning"
                          true -> "border-l-transparent"
                        end
                      ]}>
                        <%!-- Fila principal: miniatura + nombre + controles --%>
                        <% item_image_url =
                          if item.product_id, do: nil, else: item.menu_item.image_url %>
                        <div class="flex items-start gap-3">
                          <div class="relative size-12 rounded-lg bg-base-200 shrink-0 overflow-hidden">
                            <%= if is_binary(item_image_url) and item_image_url != "" do %>
                              <img
                                src={item_image_url}
                                alt=""
                                class={[
                                  "absolute inset-0 w-full h-full object-cover",
                                  cancelled? && "grayscale"
                                ]}
                              />
                            <% else %>
                              <span class="absolute inset-0 flex items-center justify-center">
                                <img
                                  src="/images/brand/logo-color.webp"
                                  alt=""
                                  class="h-5 w-auto opacity-20"
                                />
                              </span>
                            <% end %>
                          </div>
                          <div class="flex-1 min-w-0">
                            <div class="flex items-center gap-2 flex-wrap">
                              <div class="flex-1 min-w-[8rem]">
                                <div class="flex items-center gap-1.5 flex-wrap">
                                  <p class={[
                                    "text-sm font-semibold leading-tight",
                                    if(cancelled?,
                                      do: "line-through text-base-content/70",
                                      else: "text-base-content"
                                    )
                                  ]}>
                                    <%= if item.product_id do %>
                                      <span class="text-accent">+</span> {item.product.name}
                                    <% else %>
                                      {item.menu_item.name}
                                    <% end %>
                                  </p>
                                  <%= if item.package_id do %>
                                    <span class="badge badge-xs badge-primary gap-0.5">
                                      <.icon name="hero-gift" class="size-2.5" /> Paquete
                                    </span>
                                  <% end %>
                                  <%= if item.loyalty_redemption_id do %>
                                    <span class="badge badge-xs badge-success gap-0.5">🎁 Recompensa</span>
                                  <% end %>
                                  <%= if overdue? do %>
                                    <span class="badge badge-xs badge-error motion-safe:animate-pulse">+15 min</span>
                                  <% end %>
                                  <%= if item.status == "ready" and not cancelled? do %>
                                    <span class="badge badge-xs badge-success motion-safe:animate-pulse">
                                      ¡Listo!
                                    </span>
                                  <% end %>
                                  <%= if served? do %>
                                    <span class="badge badge-xs badge-ghost">Servido</span>
                                  <% end %>
                                </div>
                                <p class="text-xs text-base-content/70 mt-0.5">
                                  <%= if cancelled? do %>
                                    <span class="text-error font-medium">
                                      {if item.status == "cancelled_waste",
                                        do: "Cancelado — desperdicio",
                                        else: "Cancelado"}
                                    </span>
                                  <% else %>
                                    <%= if item.product_id do %>
                                      <span :if={item.portion_quantity}>
                                        {format_qty(item.portion_quantity)} {item.product.unit} ·
                                      </span>
                                      <span class="text-warning font-medium">Cocina</span>
                                    <% else %>
                                      <%= if item.loyalty_redemption_id do %>
                                        <span class="text-success font-medium">Cortesía · $0</span> ·
                                      <% else %>
                                        <%= if item.discount_percentage > 0 do %>
                                          <span class="line-through text-base-content/50">
                                            ${format_price(item.unit_price || item.menu_item.price)}
                                          </span>
                                          <span class="text-success font-semibold">
                                            ${format_price(
                                              CRC.Orders.OrderItem.effective_unit_price(item)
                                            )} c/u
                                          </span>
                                          <span class="badge badge-xs badge-success">
                                            -{item.discount_percentage}%
                                          </span>
                                          ·
                                        <% else %>
                                          ${format_price(item.unit_price || item.menu_item.price)} c/u ·
                                        <% end %>
                                      <% end %>
                                      <span class={station_text_class(item.menu_item.destination)}>
                                        {station_label(item.menu_item.destination)}
                                      </span>
                                    <% end %>
                                  <% end %>
                                </p>
                                <%!-- "Para quién" badge (no pendiente) --%>
                                <%= if not is_nil(item.for_person) and item.for_person != "" and item.status != "pending" do %>
                                  <span class="badge badge-xs badge-ghost mt-0.5">
                                    👤 {item.for_person}
                                  </span>
                                <% end %>
                              </div>

                              <%!-- Controles derechos --%>
                              <div class="flex items-center flex-wrap justify-end gap-1 shrink-0">
                                <%!-- Servir --%>
                                <%= if item.status == "ready" and @order.status != "closed" do %>
                                  <button
                                    class="btn btn-sm btn-success gap-1"
                                    phx-click="mark_item_served"
                                    phx-value-id={item.id}
                                  >
                                    <.icon name="hero-check" class="size-4" /> Servir
                                  </button>
                                <% end %>

                                <%!-- Más: abre extras, descuento, sin, variantes, para quién y nota --%>
                                <%= if item.status == "pending" and not is_nil(item.menu_item_id) and is_nil(item.loyalty_redemption_id) and @order.status != "closed" do %>
                                  <button
                                    class={[
                                      "btn h-11 min-h-11 gap-1 px-3",
                                      if(@expanded_item_id == item.id,
                                        do: "btn-primary",
                                        else: "btn-outline btn-primary"
                                      )
                                    ]}
                                    phx-click="toggle_item_more"
                                    phx-value-id={item.id}
                                    aria-expanded={to_string(@expanded_item_id == item.id)}
                                    aria-label={"Más opciones de #{item.menu_item.name}"}
                                  >
                                    <.icon name="hero-adjustments-horizontal" class="size-5" /> Más
                                  </button>
                                <% end %>

                                <%!-- Repetir --%>
                                <%= if not cancelled? and not served? and not is_nil(item.menu_item_id) and item.status in ["sent", "ready"] and @order.status != "closed" do %>
                                  <button
                                    aria-label={"Repetir #{item.menu_item.name}"}
                                    class="btn btn-ghost btn-circle size-11 min-h-11 text-primary"
                                    phx-click="repeat_item"
                                    phx-value-menu-item-id={item.menu_item_id}
                                    title="Repetir"
                                  >
                                    <.icon name="hero-arrow-path" class="size-5" />
                                  </button>
                                <% end %>

                                <%!-- Cantidad (fija en las líneas de recompensa) --%>
                                <%= if not cancelled? and not served? and is_nil(item.loyalty_redemption_id) do %>
                                  <div class="flex items-center">
                                    <button
                                      aria-label={"Quitar uno de #{item_label(item)}"}
                                      class="btn btn-ghost btn-circle size-11 min-h-11"
                                      phx-click="decrement_item"
                                      phx-value-id={item.id}
                                      disabled={item.quantity <= 1 or locked?(@order)}
                                    >
                                      <.icon name="hero-minus" class="size-5" />
                                    </button>
                                    <span class="w-8 text-center text-base font-bold">{item.quantity}</span>
                                    <% max_qty = item_max_quantity(item) %>
                                    <button
                                      aria-label={"Agregar uno de #{item_label(item)}"}
                                      class="btn btn-ghost btn-circle size-11 min-h-11"
                                      phx-click="increment_item"
                                      phx-value-id={item.id}
                                      disabled={
                                        locked?(@order) or
                                          (max_qty != nil and item.quantity >= max_qty)
                                      }
                                      title={
                                        if max_qty != nil and item.quantity >= max_qty,
                                          do: "Sin stock suficiente",
                                          else: nil
                                      }
                                    >
                                      <.icon name="hero-plus" class="size-5" />
                                    </button>
                                  </div>
                                <% end %>

                                <%!-- Eliminar / cancelar (las líneas de recompensa se quitan desde el banner) --%>
                                <%= if not cancelled? and not served? and is_nil(item.loyalty_redemption_id) and @order.status != "closed" do %>
                                  <%= if item.status == "pending" do %>
                                    <div class="flex items-center ml-2 pl-2 border-l border-base-300">
                                      <button
                                        id={"rm-ask-#{item.id}"}
                                        aria-label={"Eliminar #{item_label(item)}"}
                                        class="btn btn-ghost btn-circle size-11 min-h-11 text-error"
                                        phx-click={
                                          JS.hide(to: "#rm-ask-#{item.id}")
                                          |> JS.show(to: "#rm-ok-#{item.id}", display: "flex")
                                        }
                                      >
                                        <.icon name="hero-trash" class="size-5" />
                                      </button>
                                      <div id={"rm-ok-#{item.id}"} class="hidden items-center gap-1">
                                        <button
                                          class="btn btn-error h-11 min-h-11 px-3"
                                          phx-click="remove_item"
                                          phx-value-id={item.id}
                                        >
                                          ¿Quitar?
                                        </button>
                                        <button
                                          class="btn btn-ghost h-11 min-h-11 px-3"
                                          phx-click={
                                            JS.show(to: "#rm-ask-#{item.id}", display: "inline-flex")
                                            |> JS.hide(to: "#rm-ok-#{item.id}")
                                          }
                                        >
                                          No
                                        </button>
                                      </div>
                                    </div>
                                  <% else %>
                                    <button
                                      aria-label={"Cancelar #{item_label(item)}"}
                                      class="btn btn-ghost btn-circle size-11 min-h-11 text-error ml-2"
                                      phx-click="request_cancel_item"
                                      phx-value-id={item.id}
                                    >
                                      <.icon name="hero-x-circle" class="size-5" />
                                    </button>
                                  <% end %>
                                <% end %>
                              </div>
                            </div>

                            <%!-- Resumen de lo elegido, con "Más" cerrado --%>
                            <% summary = item_summary(item, @order.order_items) %>
                            <%= if item.status == "pending" and not is_nil(item.menu_item_id) and is_nil(item.loyalty_redemption_id) and @expanded_item_id != item.id and summary != [] do %>
                              <p class="mt-1.5 text-xs text-base-content/75 flex flex-wrap gap-x-3 gap-y-0.5">
                                <span :for={part <- summary}>{part}</span>
                              </p>
                            <% end %>

                            <%!-- Más opciones (solo pendientes, no recompensas) --%>
                            <%= if item.status == "pending" and not is_nil(item.menu_item_id) and is_nil(item.loyalty_redemption_id) and @expanded_item_id == item.id do %>
                              <div class="mt-3 space-y-3 rounded-xl bg-base-200/50 p-3">
                                <div class="flex flex-wrap gap-2">
                                  <%= if not cancelled? and not served? and not is_nil(item.menu_item_id) and is_nil(item.package_id) and is_nil(item.loyalty_redemption_id) and item.status == "pending" and MapSet.member?(@menu_item_ids_with_extras, item.menu_item_id) do %>
                                    <button
                                      class={[
                                        "btn h-11 min-h-11 gap-1 px-3",
                                        if(
                                          @selected_menu_item &&
                                            @selected_menu_item.id == item.menu_item_id,
                                          do: "btn-accent",
                                          else: "btn-outline btn-accent"
                                        )
                                      ]}
                                      phx-click="select_menu_item_extras"
                                      phx-value-id={item.menu_item_id}
                                      title="Agregar extras"
                                    >
                                      <.icon name="hero-plus-circle" class="size-5" /> Extras
                                    </button>
                                  <% end %>
                                  <button
                                    class={[
                                      "btn h-11 min-h-11 gap-1 px-3",
                                      if(
                                        @discounting_item_id == item.id or
                                          item.discount_percentage > 0,
                                        do: "btn-success",
                                        else: "btn-outline btn-success"
                                      )
                                    ]}
                                    phx-click="toggle_item_discount"
                                    phx-value-id={item.id}
                                    title="Descuento solo a este platillo"
                                  >
                                    <.icon name="hero-receipt-percent" class="size-5" />
                                    {if item.discount_percentage > 0,
                                      do: "Descuento #{item.discount_percentage}%",
                                      else: "Descuento"}
                                  </button>
                                </div>

                                <%= if @discounting_item_id == item.id do %>
                                  <div class="space-y-2">
                                    <p class="text-xs font-semibold text-base-content/80">
                                      Descuento solo a este platillo
                                    </p>
                                    <div class="flex flex-wrap gap-2">
                                      <%= for pct <- [10, 15, 20, 50] do %>
                                        <button
                                          class={[
                                            "btn h-11 min-h-11 px-4",
                                            if(item.discount_percentage == pct,
                                              do: "btn-success",
                                              else: "btn-outline btn-success"
                                            )
                                          ]}
                                          phx-click="set_item_discount"
                                          phx-value-item_id={item.id}
                                          phx-value-pct={pct}
                                        >
                                          {pct}%
                                        </button>
                                      <% end %>
                                    </div>
                                    <form
                                      phx-submit="set_item_discount"
                                      class="flex flex-wrap items-center gap-2"
                                    >
                                      <input type="hidden" name="item_id" value={item.id} />
                                      <input
                                        type="number"
                                        name="pct"
                                        min="0"
                                        max="100"
                                        step="1"
                                        inputmode="numeric"
                                        value={item.discount_percentage}
                                        class="input input-bordered h-11 w-24"
                                        aria-label="Otro porcentaje de descuento"
                                      />
                                      <span class="text-sm">%</span>
                                      <button type="submit" class="btn btn-success h-11 min-h-11 px-4">
                                        Aplicar
                                      </button>
                                      <%= if item.discount_percentage > 0 do %>
                                        <button
                                          type="button"
                                          class="btn btn-ghost h-11 min-h-11 px-3 text-error"
                                          phx-click="set_item_discount"
                                          phx-value-item_id={item.id}
                                          phx-value-pct="0"
                                        >
                                          Quitar descuento
                                        </button>
                                      <% end %>
                                    </form>
                                  </div>
                                <% end %>

                                <%!-- Exclusiones --%>
                                <%= if item.menu_item.menu_item_ingredients != [] do %>
                                  <div class="flex flex-wrap items-center gap-1">
                                    <span class="text-xs text-base-content/65 shrink-0">Sin:</span>
                                    <%= for mii <- item.menu_item.menu_item_ingredients do %>
                                      <% excl? =
                                        Enum.any?(item.exclusions, &(&1.product_id == mii.product_id)) %>
                                      <button
                                        phx-click="toggle_exclusion"
                                        phx-value-order_item_id={item.id}
                                        phx-value-product_id={mii.product_id}
                                        class={[
                                          "badge badge-sm cursor-pointer select-none transition-all",
                                          if(excl?,
                                            do: "badge-error line-through",
                                            else: "badge-ghost hover:badge-warning"
                                          )
                                        ]}
                                      >
                                        {mii.product.name}
                                      </button>
                                    <% end %>
                                  </div>
                                <% end %>

                                <%!-- Variantes --%>
                                <%= for mii <- item.menu_item.menu_item_ingredients do %>
                                  <% active_variants = Enum.filter(mii.product.variants, & &1.active) %>
                                  <%= if active_variants != [] do %>
                                    <% sel =
                                      find_selected_variant(
                                        @order.order_items,
                                        item.menu_item_id,
                                        mii.product_id
                                      ) %>
                                    <div class="flex flex-wrap items-center gap-1">
                                      <span class="text-xs text-base-content/65 shrink-0">
                                        {mii.product.name}:
                                      </span>
                                      <%= for variant <- active_variants do %>
                                        <% selected? = sel != nil and sel.variant_id == variant.id %>
                                        <button
                                          phx-click="select_variant"
                                          phx-value-menu_item_id={item.menu_item_id}
                                          phx-value-variant_id={variant.id}
                                          phx-value-product_id={mii.product_id}
                                          class={[
                                            "badge badge-sm cursor-pointer select-none transition-all",
                                            if(selected?,
                                              do: "badge-primary",
                                              else: "badge-ghost hover:badge-primary"
                                            )
                                          ]}
                                        >
                                          {variant.name}
                                          <%= if Decimal.compare(variant.extra_charge, Decimal.new(0)) == :gt do %>
                                            <span class="opacity-60 ml-0.5">
                                              +${format_price(variant.extra_charge)}
                                            </span>
                                          <% end %>
                                        </button>
                                      <% end %>
                                    </div>
                                  <% end %>
                                <% end %>

                                <%!-- Para quién --%>
                                <div class="flex flex-wrap items-center gap-1">
                                  <%= if used_persons != [] do %>
                                    <%= for person <- used_persons do %>
                                      <button
                                        type="button"
                                        class={[
                                          "badge badge-xs cursor-pointer select-none transition-all",
                                          if(item.for_person == person,
                                            do: "badge-primary",
                                            else: "badge-ghost hover:badge-primary"
                                          )
                                        ]}
                                        phx-click="set_item_for_person"
                                        phx-value-item_id={item.id}
                                        phx-value-for_person={person}
                                      >
                                        👤 {person}
                                      </button>
                                    <% end %>
                                    <%= if item.for_person && item.for_person != "" do %>
                                      <button
                                        type="button"
                                        class="badge badge-xs badge-ghost cursor-pointer hover:badge-error select-none"
                                        phx-click="set_item_for_person"
                                        phx-value-item_id={item.id}
                                        phx-value-for_person=""
                                      >
                                        ✕
                                      </button>
                                    <% end %>
                                  <% end %>
                                  <form phx-change="set_item_for_person" class="flex-1 min-w-[8rem]">
                                    <input type="hidden" name="item_id" value={item.id} />
                                    <div class="flex items-center gap-1">
                                      <span class="text-xs shrink-0 select-none leading-none">👤</span>
                                      <input
                                        type="text"
                                        name="for_person"
                                        maxlength="50"
                                        class="input input-xs flex-1 border-base-300 text-xs placeholder-base-content/30"
                                        placeholder="¿Para quién?"
                                        value={item.for_person || ""}
                                        phx-debounce="600"
                                      />
                                    </div>
                                  </form>
                                </div>

                                <%!-- Nota --%>
                                <form phx-change="set_item_note">
                                  <input type="hidden" name="item_id" value={item.id} />
                                  <div class="flex items-center gap-1">
                                    <span class="text-xs shrink-0 select-none">📝</span>
                                    <input
                                      type="text"
                                      name="note"
                                      class="input input-xs flex-1 border-base-300 text-xs placeholder-base-content/30"
                                      placeholder="Nota para cocina…"
                                      value={item.notes || ""}
                                      phx-debounce="600"
                                    />
                                  </div>
                                </form>
                              </div>
                            <% end %>

                            <%!-- Badges de sólo lectura para enviados/listos --%>
                            <% sent_variants = get_variant_items(@order.order_items, item) %>
                            <%= if item.status in ["sent", "ready"] and sent_variants != [] do %>
                              <div class="flex flex-wrap gap-1 mt-1.5">
                                <%= for vi <- sent_variants do %>
                                  <span class="badge badge-xs badge-primary">{vi.variant.name}</span>
                                  <%= if vi.unit_price && Decimal.compare(vi.unit_price, Decimal.new(0)) == :gt do %>
                                    <span class="text-xs text-primary font-medium">
                                      +${format_price(vi.unit_price)}
                                    </span>
                                  <% end %>
                                <% end %>
                              </div>
                            <% end %>
                            <%= if item.status in ["sent", "ready"] and item.exclusions != [] do %>
                              <div class="flex flex-wrap items-center gap-1 mt-1.5">
                                <span class="text-xs text-warning font-semibold">Sin:</span>
                                <%= for excl <- item.exclusions do %>
                                  <span class="badge badge-xs badge-warning">{excl.product.name}</span>
                                <% end %>
                              </div>
                            <% end %>
                            <%= if item.status in ["sent", "ready"] and not is_nil(item.notes) and item.notes != "" do %>
                              <p class="text-xs text-base-content/70 italic mt-1.5 flex items-center gap-1">
                                <span class="select-none">📝</span> {item.notes}
                              </p>
                            <% end %>
                          </div>
                        </div>
                      </div>
                    <% end %>
                  <% end %>
                </div>
              </div>

              <%!-- Footer (estático) --%>
              <div class="shrink-0 px-4 py-2.5 border-t border-base-300 space-y-1.5">
                <%= if @order.order_items != [] do %>
                  <% total = Orders.calculate_order_total(@order) %>
                  <div class="flex items-center justify-between px-1">
                    <span class="text-xs text-base-content/70">Total</span>
                    <span class="text-lg font-bold text-primary">${format_price(total)}</span>
                  </div>
                <% end %>
                <% pending = pending_items(@order) %>
                <%= cond do %>
                  <% @order.status == "closed" -> %>
                    <div class="flex gap-2">
                      <a href="/mesa" class="btn btn-sm btn-ghost btn-grow flex-1">
                        <.icon name="hero-arrow-left" class="size-4" /> Volver
                      </a>
                      <%= if @order.order_items != [] do %>
                        <button
                          class="btn btn-sm btn-accent btn-grow flex-1"
                          phx-click="generate_bill"
                        >
                          <.icon name="hero-qr-code" class="size-4" /> Mostrar QR
                        </button>
                      <% end %>
                    </div>
                  <% parked?(@order) -> %>
                    <div class="rounded-xl bg-warning/10 border border-warning/30 px-3 py-1.5 text-xs text-warning-content">
                      <.icon name="hero-pause-circle" class="size-4 inline align-text-bottom" />
                      Cuenta en pausa — el cliente paga después.
                    </div>
                    <button
                      class="btn btn-sm btn-success btn-grow w-full"
                      phx-click="show_payment_step"
                    >
                      <.icon name="hero-credit-card" class="size-4" /> Cobrar cuenta
                    </button>
                    <div class="flex gap-2">
                      <button
                        class="btn btn-sm btn-outline btn-grow flex-1"
                        phx-click="unpark_order"
                        data-confirm="Reactivar la cuenta para seguir agregando platillos?"
                      >
                        <.icon name="hero-arrow-path" class="size-4" /> Reactivar
                      </button>
                      <a href="/mesa" class="btn btn-sm btn-ghost btn-grow flex-1">
                        <.icon name="hero-arrow-left" class="size-4" /> Volver
                      </a>
                    </div>
                  <% true -> %>
                    <button
                      class="btn btn-sm btn-primary btn-grow w-full"
                      phx-click="send_to_kitchen"
                      disabled={pending == []}
                    >
                      <.icon
                        name={
                          if all_pending_retail?(pending),
                            do: "hero-shopping-bag",
                            else: "hero-paper-airplane"
                        }
                        class="size-4"
                      />
                      {send_button_label(@order.status, pending)}
                      <%= if pending != [] do %>
                        <span class="badge badge-sm badge-primary-content/30">
                          {length(pending)}
                        </span>
                      <% end %>
                    </button>
                    <%= if @order.order_items == [] and @order.status == "open" do %>
                      <button
                        class="btn btn-sm btn-outline btn-error btn-grow w-full"
                        phx-click="cancel_order"
                        data-confirm="¿Cancelar esta comanda?"
                      >
                        <.icon name="hero-x-mark" class="size-4" /> Cancelar comanda
                      </button>
                    <% end %>
                    <%= if @order.order_items != [] do %>
                      <div class="flex gap-2">
                        <button
                          class="btn btn-sm btn-outline btn-success btn-grow flex-1"
                          phx-click="show_payment_step"
                        >
                          <.icon name="hero-credit-card" class="size-4" /> Cobrar y cerrar cuenta
                        </button>
                        <button
                          class="btn btn-sm btn-outline btn-grow flex-1"
                          phx-click="park_order"
                          data-confirm="El cliente paga después. Se libera la mesa. ¿Dejar la cuenta abierta?"
                        >
                          <.icon name="hero-pause-circle" class="size-4" /> Dejar cuenta abierta
                        </button>
                      </div>
                    <% end %>
                <% end %>
              </div>
            </div>
          </div>
        </div>

        <%!-- Teléfono, vista Menú: total a la vista y acceso directo a la comanda --%>
        <%= if @mobile_view == :menu and dish_count(@order) > 0 do %>
          <button
            class="lg:hidden shrink-0 btn btn-primary min-h-12 h-12 w-full justify-between rounded-2xl"
            phx-click="set_mobile_view"
            phx-value-view="comanda"
          >
            <span class="flex items-center gap-2">
              <.icon name="hero-clipboard-document-list" class="size-5" />
              Ver comanda · {dish_count(@order)}
            </span>
            <span class="font-bold">${format_price(Orders.calculate_order_total(@order))}</span>
          </button>
        <% end %>
      </div>
    </div>

    <%!-- ── Modal de cambio de mesa ──────────────────────────────────────────── --%>
    <%= if @change_table_modal do %>
      <div class="fixed inset-0 z-40 bg-black/60 backdrop-blur-sm" phx-click="close_change_table">
      </div>
      <div
        role="dialog"
        aria-modal="true"
        phx-window-keydown="close_change_table"
        phx-key="Escape"
        class="fixed inset-0 z-50 flex items-end sm:items-center justify-center p-4 pointer-events-none"
      >
        <div class="bg-base-100 rounded-t-3xl sm:rounded-2xl shadow-2xl w-full sm:max-w-sm overflow-hidden pointer-events-auto max-h-[85vh] flex flex-col">
          <div class="px-4 py-3 border-b border-base-300 flex items-center justify-between gap-2 shrink-0">
            <div class="min-w-0">
              <p class="text-sm font-semibold text-base-content">Cambiar mesa</p>
              <p class="text-xs text-base-content/70">
                Mueve esta comanda a una mesa disponible
              </p>
            </div>
            <button
              aria-label="Cerrar"
              class="btn btn-xs btn-ghost shrink-0"
              phx-click="close_change_table"
            >
              <.icon name="hero-x-mark" class="size-3.5" />
            </button>
          </div>
          <div class="p-4 overflow-y-auto">
            <%= if @available_tables == [] do %>
              <p class="text-sm text-base-content/65 text-center py-6">
                No hay mesas disponibles en este momento.
              </p>
            <% else %>
              <div class="grid grid-cols-2 gap-2.5">
                <%= for table <- Enum.sort_by(@available_tables, & &1.number) do %>
                  <button
                    class="rounded-xl border-2 border-transparent bg-base-200/60 hover:border-primary/40 hover:bg-primary/5 p-3 flex flex-col items-start gap-0.5 text-left transition-all active:scale-95"
                    phx-click="select_new_table"
                    phx-value-id={table.id}
                  >
                    <span class="text-sm font-bold text-base-content">Mesa {table.number}</span>
                    <%= if table.label && table.label != "" do %>
                      <span class="text-xs text-base-content/70">{table.label}</span>
                    <% end %>
                  </button>
                <% end %>
              </div>
            <% end %>
          </div>
        </div>
      </div>
    <% end %>

    <%!-- ── Modal de extras del platillo seleccionado ─────────────────────────── --%>
    <%= if @selected_menu_item && @order.status != "closed" do %>
      <div class="fixed inset-0 z-40 bg-black/60 backdrop-blur-sm" phx-click="clear_extras"></div>
      <div
        role="dialog"
        aria-modal="true"
        phx-window-keydown="clear_extras"
        phx-key="Escape"
        class="fixed inset-0 z-50 flex items-end sm:items-center justify-center p-4 pointer-events-none"
      >
        <div class="bg-base-100 rounded-t-3xl sm:rounded-2xl shadow-2xl w-full sm:max-w-md overflow-hidden pointer-events-auto">
          <div class="px-4 py-3 border-b border-accent/20 bg-accent/5 flex items-center justify-between gap-2">
            <div class="flex items-center gap-2 min-w-0">
              <.icon name="hero-plus-circle" class="size-4 text-accent shrink-0" />
              <div class="min-w-0">
                <p class="text-sm font-semibold text-base-content truncate">
                  Extras — {@selected_menu_item.name}
                </p>
                <p class="text-xs text-base-content/70">Toca para agregar a la comanda</p>
              </div>
            </div>
            <button aria-label="Cerrar" class="btn btn-xs btn-ghost shrink-0" phx-click="clear_extras">
              <.icon name="hero-x-mark" class="size-3.5" />
            </button>
          </div>
          <div class="p-4">
            <%= if @extras == [] do %>
              <p class="text-sm text-base-content/65 text-center py-2">
                Sin extras configurados para este platillo.
              </p>
            <% else %>
              <div class="flex flex-wrap gap-2">
                <%= for {product, portion_qty, sale_price} <- @extras do %>
                  <% extra_price =
                    if sale_price && Decimal.compare(sale_price, Decimal.new(0)) == :gt,
                      do: Decimal.round(sale_price, 2),
                      else: nil %>
                  <button
                    class="btn btn-sm btn-outline btn-accent gap-1.5"
                    phx-click="add_extra"
                    phx-value-product_id={product.id}
                    phx-value-portion_qty={Decimal.to_string(portion_qty)}
                    phx-value-sale_price={if sale_price, do: Decimal.to_string(sale_price), else: "0"}
                  >
                    <.icon name="hero-plus" class="size-3" />
                    {product.name}
                    <span class="text-xs opacity-70">
                      {format_qty(portion_qty)} {product.unit}
                      <%= if extra_price do %>
                        · +${format_price(extra_price)}
                      <% end %>
                    </span>
                  </button>
                <% end %>
              </div>
            <% end %>
          </div>
        </div>
      </div>
    <% end %>

    <%!-- ── Modal de cobro ────────────────────────────────────────────────────── --%>
    <%= if @payment_step do %>
      <div class="fixed inset-0 z-40 bg-black/60 backdrop-blur-sm" phx-click="cancel_payment"></div>
      <div
        role="dialog"
        aria-modal="true"
        phx-window-keydown="cancel_payment"
        phx-key="Escape"
        class="fixed inset-0 z-50 flex items-end sm:items-center justify-center pointer-events-none"
      >
        <div class="bg-base-100 rounded-t-3xl sm:rounded-2xl shadow-2xl w-full sm:max-w-md overflow-hidden pointer-events-auto">
          <%!-- Header del modal --%>
          <div class="px-5 pt-5 pb-4 border-b border-base-300 flex items-center justify-between">
            <div>
              <h3 class="font-bold text-lg">Cobrar cuenta</h3>
              <p class="text-sm text-base-content/70">{@order.customer_name}</p>
            </div>
            <button
              aria-label="Cerrar"
              class="btn btn-sm btn-ghost btn-circle"
              phx-click="cancel_payment"
            >
              <.icon name="hero-x-mark" class="size-5" />
            </button>
          </div>

          <div class="px-5 py-4 space-y-4 overflow-y-auto max-h-[80vh]">
            <%!-- Selector de descuento --%>
            <div class="space-y-2">
              <p class="text-xs font-semibold text-base-content/70 uppercase tracking-wide">
                Descuento
              </p>
              <div class="flex flex-wrap gap-2">
                <button
                  class={[
                    "btn btn-sm rounded-full",
                    if(@discount_pct == 0,
                      do: "btn-primary",
                      else: "btn-ghost border border-base-300"
                    )
                  ]}
                  phx-click="set_discount_pct"
                  phx-value-pct="0"
                >
                  Sin descuento
                </button>
                <%= for d <- @discounts do %>
                  <button
                    class={[
                      "btn btn-sm rounded-full",
                      if(@discount_pct == d.percentage,
                        do: "btn-primary",
                        else: "btn-ghost border border-base-300"
                      )
                    ]}
                    phx-click="set_discount_pct"
                    phx-value-pct={d.percentage}
                  >
                    {d.name} · {d.percentage}%
                  </button>
                <% end %>
              </div>
            </div>

            <%!-- Total --%>
            <% subtotal = Orders.calculate_order_total(@order) %>
            <% total = apply_discount_to_total(subtotal, @discount_pct || 0) %>
            <div class="bg-base-200 rounded-2xl p-4 text-center space-y-1">
              <%= if @discount_pct && @discount_pct > 0 do %>
                <p class="text-base text-base-content/70 line-through">${format_price(subtotal)}</p>
                <p class="text-xs text-success font-semibold">–{@discount_pct}% aplicado</p>
              <% end %>
              <p class="text-4xl font-bold text-primary">${format_price(total)}</p>
              <p class="text-xs text-base-content/70">Total a cobrar</p>
            </div>

            <%!-- División de cuenta --%>
            <div class="flex items-center gap-2">
              <.icon name="hero-users" class="size-4 text-base-content/65 shrink-0" />
              <span class="text-sm text-base-content/70">Dividir entre</span>
              <input
                type="number"
                inputmode="numeric"
                min="2"
                max="20"
                class="input input-sm input-bordered w-16 text-center"
                placeholder="2"
                value={@split_input}
                phx-keyup="update_split_input"
                phx-value-value={@split_input}
                phx-debounce="200"
              />
              <span class="text-sm text-base-content/70">personas</span>
              <%= if @split_count do %>
                <button
                  aria-label="Cerrar"
                  class="btn btn-xs btn-ghost text-base-content/65"
                  phx-click="clear_split"
                >
                  <.icon name="hero-x-mark" class="size-3" />
                </button>
              <% end %>
            </div>
            <%= if @split_count do %>
              <div class="bg-primary/10 rounded-xl px-4 py-3 text-center">
                <p class="text-xs text-base-content/70">Cada persona paga</p>
                <p class="text-2xl font-bold text-primary">
                  ${format_price(Decimal.div(total, Decimal.new(@split_count)))}
                </p>
                <p class="text-xs text-base-content/65">
                  {@split_count} personas · total ${format_price(total)}
                </p>
              </div>
            <% end %>

            <%!-- Método de pago --%>
            <div class="space-y-2">
              <p class="text-xs font-semibold text-base-content/70 uppercase tracking-wide">
                Método de pago
              </p>
              <div class="grid grid-cols-3 gap-2">
                <%= for {label, value, icon} <- [
                  {"Efectivo", "efectivo", "hero-banknotes"},
                  {"Tarjeta", "tarjeta", "hero-credit-card"},
                  {"Transferencia", "transferencia", "hero-device-phone-mobile"}
                ] do %>
                  <button
                    class={[
                      "btn flex-col h-auto py-3 gap-1.5 rounded-xl border-2 transition-all",
                      if(@payment_method == value,
                        do: "btn-primary border-primary",
                        else: "btn-ghost border-base-300 hover:border-primary/40"
                      )
                    ]}
                    phx-click="set_payment_method"
                    phx-value-method={value}
                  >
                    <.icon name={icon} class="size-5" />
                    <span class="text-xs font-medium">{label}</span>
                  </button>
                <% end %>
              </div>
            </div>

            <%!-- Monto en efectivo --%>
            <%= if @payment_method == "efectivo" do %>
              <div class="space-y-2">
                <p class="text-xs font-semibold text-base-content/70 uppercase tracking-wide">
                  ¿Con cuánto paga?
                </p>
                <input
                  type="number"
                  inputmode="decimal"
                  step="10"
                  min="0"
                  class="input input-bordered w-full text-2xl font-bold text-center h-16"
                  placeholder={"$ #{format_price(total)}"}
                  value={@amount_paid_input}
                  phx-keyup="update_amount_paid"
                  phx-value-value={@amount_paid_input}
                  phx-debounce="150"
                />
                <%= if @change_due do %>
                  <div class={[
                    "flex items-center justify-between rounded-xl px-4 py-3",
                    if(Decimal.lt?(@change_due, Decimal.new(0)),
                      do: "bg-error/10 border-2 border-error/30",
                      else: "bg-success/10 border-2 border-success/30"
                    )
                  ]}>
                    <span class="font-semibold text-sm">
                      {if Decimal.lt?(@change_due, Decimal.new(0)), do: "Falta:", else: "Cambio:"}
                    </span>
                    <span class={[
                      "text-2xl font-bold",
                      if(Decimal.lt?(@change_due, Decimal.new(0)),
                        do: "text-error",
                        else: "text-success"
                      )
                    ]}>
                      ${@change_due |> Decimal.abs() |> format_price()}
                    </span>
                  </div>
                <% end %>
              </div>
            <% end %>

            <%!-- Confirmar --%>
            <% can_confirm? =
              @discount_pct != nil and
                @payment_method != nil and
                (@payment_method != "efectivo" or
                   (@change_due != nil and not Decimal.lt?(@change_due, Decimal.new(0)))) %>
            <button
              class={[
                "btn w-full btn-lg",
                if(can_confirm?, do: "btn-success", else: "btn-disabled opacity-40")
              ]}
              phx-click="confirm_close_order"
              disabled={!can_confirm?}
            >
              <.icon name="hero-check-circle" class="size-6" /> Confirmar cobro
            </button>
          </div>
        </div>
      </div>
    <% end %>

    <%!-- ── Modal de cuenta / QR ──────────────────────────────────────────────── --%>
    <%= if @bill_modal do %>
      <div class="fixed inset-0 z-40 bg-black/60" phx-click="close_bill_modal"></div>
      <div
        role="dialog"
        aria-modal="true"
        phx-window-keydown="close_bill_modal"
        phx-key="Escape"
        class="fixed inset-0 z-50 flex items-center justify-center p-4 pointer-events-none"
      >
        <div class="bg-base-100 rounded-2xl shadow-2xl w-full max-w-sm overflow-hidden pointer-events-auto">
          <div class="bg-primary text-primary-content px-5 py-4 flex items-center gap-3">
            <div class="flex-1 min-w-0">
              <h2 class="font-bold text-lg">Cuenta</h2>
              <p class="text-sm opacity-80 truncate">{@order.customer_name}</p>
            </div>
            <button
              aria-label="Cerrar"
              phx-click="close_bill_modal"
              class="btn btn-sm btn-ghost text-primary-content shrink-0"
            >
              <.icon name="hero-x-mark" class="size-5" />
            </button>
          </div>
          <div class="px-5 py-4 space-y-4 overflow-y-auto max-h-[70vh]">
            <% bill_lines = bill_modal_items(@order) %>
            <%= if bill_lines != [] do %>
              <div class="divide-y divide-base-200 text-sm">
                <%= for line <- bill_lines do %>
                  <div class="flex items-baseline justify-between py-2 gap-2">
                    <div class="flex-1 min-w-0">
                      <span class="font-medium">{line.name}</span>
                      <span class="text-base-content/70 ml-1">{line.quantity}×</span>
                      <%= if line.for_person && line.for_person != "" do %>
                        <span class="text-base-content/65 text-xs block">👤 {line.for_person}</span>
                      <% end %>
                    </div>
                    <span class="font-semibold shrink-0">${format_price(line.subtotal)}</span>
                  </div>
                <% end %>
              </div>
              <% bill_subtotal = Orders.calculate_order_total(@order) %>
              <% bill_total =
                if @order.status == "closed" && @order.total, do: @order.total, else: bill_subtotal %>
              <%= if @order.discount_percentage && @order.discount_percentage > 0 do %>
                <div class="flex items-center justify-between border-t border-base-300 pt-3 text-sm text-base-content/70">
                  <span>Subtotal</span>
                  <span>${format_price(bill_subtotal)}</span>
                </div>
                <div class="flex items-center justify-between text-sm text-success font-medium">
                  <span>Descuento {@order.discount_percentage}%</span>
                  <span>–${format_price(Decimal.sub(bill_subtotal, bill_total))}</span>
                </div>
              <% end %>
              <div class="flex items-center justify-between border-t border-base-300 pt-3">
                <span class="font-semibold">Total</span>
                <span class="text-2xl font-bold text-primary">${format_price(bill_total)}</span>
              </div>
            <% end %>
            <%= if @order.bill_token do %>
              <% cuenta_url = CRCWeb.Endpoint.url() <> ~p"/cuenta/#{@order.bill_token}" %>
              <div class="flex flex-col items-center gap-3 pt-2">
                <p class="text-xs text-base-content/70 text-center">
                  El cliente escanea este QR para ver su cuenta
                </p>
                <div class="bg-white p-3 rounded-xl border border-base-300 shadow-sm">
                  <img
                    src={"https://api.qrserver.com/v1/create-qr-code/?size=200x200&data=#{URI.encode_www_form(cuenta_url)}"}
                    alt="QR cuenta"
                    class="w-48 h-48 block"
                  />
                </div>
                <p class="text-xs text-base-content/65 font-mono text-center break-all">
                  {cuenta_url}
                </p>
              </div>
            <% end %>
          </div>
        </div>
      </div>
    <% end %>
    """
  end

  # ---------------------------------------------------------------------------
  # Status badge components
  # ---------------------------------------------------------------------------

  attr :status, :string, required: true

  defp order_status_badge(%{status: "open"} = assigns) do
    ~H'<span class="badge badge-info">Abierta</span>'
  end

  defp order_status_badge(%{status: "sent"} = assigns) do
    ~H'<span class="badge badge-warning">En cocina / barra</span>'
  end

  defp order_status_badge(%{status: "ready"} = assigns) do
    ~H'<span class="badge badge-success">Lista</span>'
  end

  defp order_status_badge(%{status: "closed"} = assigns) do
    ~H'<span class="badge badge-ghost">Cerrada</span>'
  end

  # ---------------------------------------------------------------------------
  # Private helpers
  # ---------------------------------------------------------------------------

  # Customer-visible bill lines: non-cancelled menu items with prices.
  # Excludes ingredient extras (product_id set) which have no customer-facing price.
  defp bill_modal_items(%{order_items: items}) do
    items
    |> Enum.filter(fn oi ->
      oi.status not in ["cancelled", "cancelled_waste"] and
        not is_nil(oi.menu_item_id) and not is_nil(oi.menu_item)
    end)
    |> Enum.map(fn oi ->
      unit_price = CRC.Orders.OrderItem.effective_unit_price(oi)

      %{
        name: oi.menu_item.name,
        for_person: oi.for_person,
        quantity: oi.quantity,
        unit_price: unit_price,
        subtotal: Decimal.mult(unit_price, Decimal.new(oi.quantity))
      }
    end)
  end

  # Dishes still counting on the bill (extras and variants hang off a dish, so they don't count).
  defp dish_count(%{order_items: items}) do
    items
    |> Enum.filter(&(&1.menu_item_id && &1.status not in ["cancelled", "cancelled_waste"]))
    |> Enum.map(& &1.quantity)
    |> Enum.sum()
  end

  defp item_label(%{product_id: pid, product: product}) when not is_nil(pid), do: product.name
  defp item_label(item), do: item.menu_item.name

  # What a pending line already carries (exclusions, variants, person, note), as short
  # phrases for the collapsed row so nothing set under "Más" is hidden from the waiter.
  defp item_summary(item, all_items) do
    exclusions =
      case Enum.map(item.exclusions, &(&1.product && &1.product.name))
           |> Enum.reject(&is_nil/1) do
        [] -> []
        names -> ["Sin " <> Enum.join(names, ", ")]
      end

    variants = all_items |> get_variant_items(item) |> Enum.map(& &1.variant.name)
    person = if item.for_person in [nil, ""], do: [], else: ["Para " <> item.for_person]
    note = if item.notes in [nil, ""], do: [], else: ["Nota: " <> String.slice(item.notes, 0, 40)]

    exclusions ++ variants ++ person ++ note
  end

  defp format_price(%Decimal{} = price) do
    price |> Decimal.round(0) |> Decimal.to_string()
  end

  # Formats a quantity removing trailing zeros without scientific notation.
  # e.g. 120.000 → "120", 0.500 → "0.5", 40.000 → "40"
  defp format_qty(%Decimal{} = qty) do
    str = qty |> Decimal.round(3) |> Decimal.to_string()

    if String.contains?(str, ".") do
      str |> String.trim_trailing("0") |> String.trim_trailing(".")
    else
      str
    end
  end

  defp pending_items(order), do: Enum.filter(order.order_items, &(&1.status == "pending"))

  # True when every pending item is a no-prep retail product — nothing will
  # actually be sent to a station, so the button copy shouldn't say so.
  defp all_pending_retail?(pending) do
    pending != [] and
      Enum.all?(pending, fn item ->
        item.menu_item_id && item.menu_item && item.menu_item.destination == "retail"
      end)
  end

  defp send_button_label(order_status, pending) do
    cond do
      all_pending_retail?(pending) -> "Confirmar venta"
      order_status == "open" -> "Enviar a cocina y barra"
      true -> "Enviar adicionales"
    end
  end

  # A comanda is read-only when it is closed or parked (waiting for the customer
  # to come back and pay). Parked comandas must be reactivated before editing.
  defp locked?(order), do: order.status == "closed" or not is_nil(order.parked_at)

  defp parked?(order), do: order.status != "closed" and not is_nil(order.parked_at)

  # Active = not yet terminal; served and cancelled items are excluded from business logic.
  defp active_items(order),
    do:
      Enum.filter(
        order.order_items,
        &(&1.status not in ["cancelled", "cancelled_waste", "served"])
      )

  # Sort for display: ready items first (need immediate action), then in-progress,
  # then served (greyed out at bottom), then cancelled (terminal, very bottom).
  defp sort_items_for_display(items) do
    rank = fn
      "ready" -> 0
      "pending" -> 1
      "sent" -> 2
      "served" -> 3
      _ -> 4
    end

    items
    |> Enum.reject(&(not is_nil(&1.variant_id)))
    |> Enum.sort_by(fn item -> rank.(item.status) end)
  end

  # Returns the variant OrderItem currently selected for a given ingredient + dish combo.
  defp find_selected_variant(order_items, menu_item_id, product_id) do
    Enum.find(order_items, fn oi ->
      oi.status == "pending" and
        not is_nil(oi.variant_id) and
        oi.for_menu_item_id == menu_item_id and
        oi.variant != nil and
        oi.variant.product_id == product_id
    end)
  end

  # Returns all variant OrderItems linked to a given menu item OrderItem.
  defp get_variant_items(order_items, item) do
    Enum.filter(order_items, fn oi ->
      not is_nil(oi.variant_id) and
        oi.for_menu_item_id == item.menu_item_id and
        oi.status not in ["cancelled", "cancelled_waste"]
    end)
  end

  defp drinks_ready_food_pending?(order) do
    active = active_items(order)
    drinks = Enum.filter(active, &item_is_drink?/1)
    food = Enum.filter(active, &(not item_is_drink?(&1)))

    drinks != [] and
      Enum.all?(drinks, &(&1.status == "ready")) and
      Enum.any?(food, &(&1.status in ["pending", "sent"]))
  end

  defp all_active_items_ready?(order) do
    active = active_items(order)
    active != [] and Enum.all?(active, &(&1.status == "ready"))
  end

  defp count_ready_drinks(order) do
    order.order_items
    |> Enum.filter(&(&1.status == "ready" and item_is_drink?(&1)))
    |> length()
  end

  defp item_is_drink?(%{menu_item: %{destination: "barra"}}), do: true
  defp item_is_drink?(_), do: false

  defp item_overdue?(%{status: "sent", sent_at: sent_at}, now) when not is_nil(sent_at) do
    DateTime.diff(now, sent_at, :second) > @overdue_secs
  end

  defp item_overdue?(_, _), do: false

  defp station_label("barra"), do: "Barra"
  defp station_label("retail"), do: "Retail"
  defp station_label(_), do: "Cocina"

  defp station_text_class("barra"), do: "text-info font-medium"
  defp station_text_class("retail"), do: "text-accent font-medium"
  defp station_text_class(_), do: "text-warning font-medium"

  # Returns the set of IDs of items currently in "ready" state.
  # Used to detect newly-ready items and trigger the notification sound.
  defp ready_item_ids(order) do
    order.order_items
    |> Enum.filter(&(&1.status == "ready"))
    |> MapSet.new(& &1.id)
  end

  # Returns the maximum quantity allowed for an order item based on current
  # ingredient stock. Returns nil when there is no recipe (unlimited).
  # The menu_item must be preloaded with menu_item_ingredients + product.
  defp item_max_quantity(%{menu_item: %{menu_item_ingredients: [_ | _]} = mi}),
    # still returns plain integer — used for +/- limit only
    do: Catalog.available_portions(mi)

  defp item_max_quantity(_), do: nil

  defp item_display_name(%{menu_item: %{name: name}}), do: name
  defp item_display_name(%{product: %{name: name}}), do: name
  defp item_display_name(_), do: "artículo"

  defp apply_discount_to_total(subtotal, 0), do: subtotal

  defp apply_discount_to_total(subtotal, pct) do
    Decimal.mult(subtotal, Decimal.new(100 - pct))
    |> Decimal.div(Decimal.new(100))
  end

  # Emoji por categoría — puramente cosmético, sin dependencia de datos.
  # Cualquier categoría nueva creada desde el admin cae en el ícono genérico
  # hasta que se agregue aquí explícitamente.
  @category_icons %{
    "brunch" => "🥐",
    "cafe-a-granel" => "🫘",
    "cafeina" => "☕",
    "extras" => "➕",
    "frias" => "🧊",
    "merch" => "🛍️",
    "mocktails" => "🍹",
    "panaderia" => "🍞",
    "panaderia-salada" => "🥖",
    "film" => "📷",
    "rev-scan" => "🎞️",
    "sanduises" => "🥪",
    "sin-cafeina" => "🍵",
    "temporada" => "⭐",
    "un-tentenpie" => "🍪"
  }

  defp category_icon(slug), do: Map.get(@category_icons, slug, "🍽️")

  defp menu_item_card(assigns) do
    desc = Map.get(assigns.menu_item, :description)
    has_desc = is_binary(desc) && String.trim(desc) != ""

    assigns =
      assigns
      |> assign(:desc, desc)
      |> assign(:has_desc, has_desc)

    ~H"""
    <% count = if is_nil(@portions), do: nil, else: @portions.count %>
    <% bottleneck = if is_nil(@portions), do: nil, else: @portions.bottleneck %>
    <% available? = is_nil(count) or count > 0 %>
    <% low_stock? = not is_nil(count) and count > 0 and count <= @low_stock_threshold %>
    <div class={[
      "rounded-xl flex flex-col border transition-all",
      cond do
        not available? -> "bg-base-100 border-error/20 opacity-60"
        low_stock? -> "bg-warning/5 border-warning/40"
        true -> "bg-base-200/50 border-transparent hover:border-base-300"
      end
    ]}>
      <div class="p-3 flex flex-col gap-2">
        <div class="flex items-start justify-between gap-2">
          <div class="min-w-0 flex flex-col gap-1">
            <p class={[
              "text-sm font-semibold leading-snug",
              if(not available?, do: "text-base-content/70", else: "text-base-content")
            ]}>
              {@menu_item.name}
            </p>
            <span
              :if={@menu_item.featured}
              class="self-start bg-accent text-accent-content text-[11px] font-semibold px-2 py-0.5 rounded-full shadow-sm"
            >
              Recomendado
            </span>
          </div>
          <span class="shrink-0 bg-primary text-primary-content text-sm font-bold px-2.5 py-1 rounded-full shadow-sm">
            ${format_price(@menu_item.price)}
          </span>
        </div>
        <p :if={@has_desc and available?} class="text-xs text-base-content/70 line-clamp-2 -mt-1">
          {@desc}
        </p>
        <%= if not available? do %>
          <p class="text-xs text-error flex items-center gap-1">
            <.icon name="hero-x-circle" class="size-3 shrink-0" />
            {if bottleneck, do: "Agotado · sin #{bottleneck}", else: "Agotado"}
          </p>
        <% else %>
          <%= if low_stock? do %>
            <p class="text-xs text-warning font-semibold flex items-center gap-1">
              <.icon name="hero-exclamation-triangle" class="size-3 shrink-0" />
              {cond do
                count == 1 and bottleneck -> "¡Solo 1! · se acaba #{bottleneck}"
                count == 1 -> "¡Es el último!"
                bottleneck -> "¡Solo #{count}! · se acaba #{bottleneck}"
                true -> "¡Solo quedan #{count}!"
              end}
            </p>
          <% end %>
        <% end %>
        <button
          class={[
            "btn btn-xs w-full mt-auto",
            cond do
              not available? -> "btn-disabled opacity-40"
              low_stock? -> "btn-warning"
              true -> "btn-primary"
            end
          ]}
          phx-click="add_item"
          phx-value-menu_item_id={@menu_item.id}
          disabled={not available?}
        >
          <%= if not available? do %>
            Agotado
          <% else %>
            <.icon name="hero-plus" class="size-3" /> Agregar
          <% end %>
        </button>
      </div>
    </div>
    """
  end

  # ── Loyalty customer row + banner ─────────────────────────────────────────
  defp reload_order_and_summary(socket, flash) do
    order = Orders.get_order!(socket.assigns.order.id)

    socket
    |> assign(:order, order)
    |> assign(:customer_summary, load_customer_summary(order))
    |> assign(:flash_msg, flash)
  end

  # If the close-order hook just pushed the customer over a loyalty tier, tell
  # the waiter so they can mention it to the customer.
  defp close_flash_message(%{customer_summary: %{pending_reward: nil}} = assigns, reloaded) do
    case load_customer_summary(reloaded) do
      %{pending_reward: %{benefit_snapshot: benefit}} ->
        "Cuenta cerrada · 🎁 #{reloaded.customer.name} ganó una recompensa: #{benefit}"

      _ ->
        base_close_message(assigns)
    end
  end

  defp close_flash_message(assigns, _reloaded), do: base_close_message(assigns)

  defp base_close_message(_assigns),
    do: "Cuenta cerrada · usa «Mostrar QR» si el cliente lo pide"

  defp personal_package?(%{customer_id: cid}), do: not is_nil(cid)
  defp personal_package?(_), do: false

  defp applied_reward_items(order) do
    Enum.filter(order.order_items, fn i ->
      not is_nil(i.loyalty_redemption_id) and i.status not in ["cancelled", "cancelled_waste"] and
        not is_nil(i.menu_item)
    end)
  end

  attr :order, :map, required: true
  attr :summary, :any, required: true
  attr :panel_open, :boolean, required: true
  attr :current_user, :map, required: true

  defp customer_row(assigns) do
    ~H"""
    <div class="space-y-2">
      <%= if @order.customer do %>
        <div class="flex items-start gap-2 rounded-xl border border-primary/30 bg-primary/5 px-3 py-2">
          <.icon name="hero-identification" class="size-4 text-primary shrink-0 mt-0.5" />
          <div class="flex-1 min-w-0">
            <div class="flex items-center gap-2 flex-wrap">
              <span class="text-sm font-semibold text-base-content">{@order.customer.name}</span>
              <%= if @summary do %>
                <span class="badge badge-xs badge-primary">
                  {@summary.visit_count} {if @summary.visit_count == 1, do: "visita", else: "visitas"}
                </span>
                <%= if @summary.pending_reward do %>
                  <span class="badge badge-xs badge-success gap-1">
                    🎁 {@summary.pending_reward.benefit_snapshot}
                  </span>
                <% end %>
                <%= if @summary.birthday_today? do %>
                  <span class="badge badge-xs badge-accent gap-1">🎂 ¡Hoy cumple!</span>
                <% end %>
              <% end %>
            </div>
            <%= if @summary && @summary.top_items != [] do %>
              <p class="text-xs text-base-content/70 mt-0.5">
                Favorito del cliente: {@summary.top_items
                |> Enum.map(fn {n, q} -> "#{n} (#{q})" end)
                |> Enum.join(" · ")}
              </p>
            <% end %>
            <%= if @summary && is_nil(@summary.pending_reward) && @summary.visits_until_next_reward do %>
              <p class="text-xs text-base-content/70 mt-0.5">
                Visitas restantes para ganar obsequio: {@summary.visits_until_next_reward}
              </p>
            <% end %>

            <%= if @order.status != "closed" and @summary do %>
              <div class="flex flex-wrap gap-1.5 mt-2">
                <button
                  :if={@summary.pending_reward}
                  type="button"
                  class="btn btn-success btn-xs gap-1"
                  phx-click="apply_reward"
                  phx-value-redemption_id={@summary.pending_reward.id}
                >
                  🎁 Aplicar: {@summary.pending_reward.benefit_snapshot}
                </button>
                <button
                  :if={@summary.birthday_grantable?}
                  type="button"
                  class="btn btn-accent btn-xs gap-1"
                  phx-click="grant_birthday"
                >
                  🎂 Dar beneficio de cumpleaños
                </button>
                <%= for it <- applied_reward_items(@order) do %>
                  <button
                    type="button"
                    class="btn btn-ghost btn-xs gap-1 text-error"
                    phx-click="remove_reward"
                    phx-value-redemption_id={it.loyalty_redemption_id}
                  >
                    <.icon name="hero-x-mark" class="size-3" /> Quitar {it.menu_item.name}
                  </button>
                <% end %>
              </div>
            <% end %>
          </div>
          <%= if @order.status != "closed" do %>
            <button
              type="button"
              class="btn btn-ghost btn-xs shrink-0"
              phx-click="remove_customer"
              data-confirm="¿Quitar el cliente de esta comanda?"
            >
              Quitar
            </button>
          <% end %>
        </div>
      <% else %>
        <%= if @order.status != "closed" do %>
          <button
            type="button"
            class="btn btn-ghost btn-xs gap-1.5 text-base-content/70"
            phx-click="toggle_customer_panel"
          >
            <.icon name="hero-identification" class="size-4" />
            {if @panel_open, do: "Cancelar", else: "Asociar cliente de lealtad"}
          </button>
        <% end %>
      <% end %>

      <%= if @panel_open and is_nil(@order.customer) do %>
        <div class="fixed inset-0 z-40 bg-black/60" phx-click="toggle_customer_panel"></div>
        <div
          role="dialog"
          aria-modal="true"
          phx-window-keydown="toggle_customer_panel"
          phx-key="Escape"
          class="fixed inset-0 z-50 flex items-center justify-center p-4 pointer-events-none"
        >
          <div class="w-full max-w-sm pointer-events-auto">
            <.live_component
              module={CustomerSearchComponent}
              id="customer-search"
              current_user={@current_user}
            />
          </div>
        </div>
      <% end %>
    </div>
    """
  end
end
