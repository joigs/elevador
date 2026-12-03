class HomeController < ApplicationController

  def index
    @user = Current.user


############################################################        ELIMINAR

    if Current.user.super && params[:export_rules] == "1"
      export_path = Rails.root.join("tmp", "rules_grupos_1_2_3_#{Time.current.to_i}.json")
      export_data = Group.where(id: [1, 2, 3]).flat_map do |g|
        g.rules.includes(:ruletype).map do |r|
          { grupo: g.id, id: r.id, code: r.code, ruletype: r.ruletype&.gygatype_number, level: r.level, ins_type: r.ins_type, point: r.point }
        end
      end
      File.write(export_path, JSON.pretty_generate(export_data))
      send_file export_path, type: "application/json", disposition: "attachment", filename: File.basename(export_path)
      DeleteTempFileJob.set(wait: 5.minutes).perform_later(export_path.to_s)
      return
    end



    ##################################################          ELIMINAR




    if @user.empresa != nil
      return redirect_to destino_inicial(@user)
    end

    if @user.admin
      inspections_scope = Inspection.where("number > 0").where(state: "abierto")
    else
      inspections_scope = Inspection.joins(:users).where(users: { id: @user.id }).where("number > 0").where(state: "abierto")
    end

    @q = inspections_scope.ransack(params[:q])
    @inspections = @q.result(distinct: true).order(ins_date: :asc)
    unless Current.user.tabla
      @pagy, @inspections = pagy_countless(@inspections, items: 10)
    end
    @facturacions = Facturacion.order(number: :desc)
    @facturacions = @facturacions.where.not(number: 0)

    @notifications, @notif_counts = current_notifications



    #parte de convenios

    @months = %w[Enero Febrero Marzo Abril Mayo Junio Julio Agosto Septiembre Octubre Noviembre Diciembre]
    @years  = (2025..Date.current.year).to_a.reverse

    sel_month = (params[:month] || Date.current.month).to_i
    sel_year  = (params[:year]  || Date.current.year).to_i

    sel_month = 1  unless (1..12).cover?(sel_month)
    sel_year  = 2025 if sel_year < 2025
    @selected_month = sel_month
    @selected_year  = sel_year

    @convenios = Convenio
                   .includes(:empresa)
                   .where(month: sel_month, year: sel_year)
                   .order("empresas.nombre")

  end

  def check_all_expirations
    Inspection.check_all_expirations
    @inspections = Inspection.where(result: "Vencido")
    @inspections.each do |inspection|
      if inspection.item.group.type_of == "escala"
        revision = inspection.ladder_revision
      elsif inspection.item.group.type_of == "ascensor"
        revision = inspection.revision
      elsif inspection.item.group.type_of == "plat"
        revision = inspection.plat_revision
      end

      if revision&.revision_colors&.any? { |rc| rc.levels.include?("G") }
        inspection.update(result: "Vencido (Rechazado)")
      else
        inspection.update(result: "Vencido (Aprobado)")
      end

    end
    redirect_to home_path, notice: 'Se han revisado los vencimientos.'
  end

  private
  def current_notifications
    notifications = []

    if Current.user.cotizar
      notifications += Notification.joins(:facturacions)
                                   .where(notification_type: [:solicitud_pendiente, :factura_pendiente])
                                   .distinct
    end

    if Current.user.solicitar
      notifications += Notification.joins(:facturacions)
                                   .where(notification_type: :entrega_pendiente)
                                   .distinct
    end

    counts = {
      inspeccion_proxima:           0,
      inspeccion_rechazada:         0,
      inspeccion_vencida_aprobada:  0,
      inspeccion_vencida_rechazada: 0
    }

    if Current.user
      latest_inspection_ids =
        Inspection.where("number > 0")
                  .select(:id, :item_id, :number)
                  .order(:item_id, number: :desc)
                  .group_by(&:item_id)
                  .values
                  .map { |inspections| inspections.first.id }

      latest_inspections_scope = Inspection.where(id: latest_inspection_ids)

      window_from = Date.current
      window_to = (Date.current + 2.months).end_of_month

      proximas_scope =
        latest_inspections_scope
          .joins(:report)
          .where(state: "Cerrado", result: "Aprobado")
          .where("reports.ending > ? AND reports.ending <= ?", window_from, window_to)
          .where(ignorar: false)

      rechazadas_scope =
        latest_inspections_scope
          .joins(:report)
          .where(state: "Cerrado", result: "Rechazado")
          .where("reports.ending > ? AND reports.ending <= ?", window_from, window_to)
          .where(ignorar: false)

      vencidas_scope =
        latest_inspections_scope
          .vencidos
          .where(ignorar: false)

      vencidas_aprobadas_scope =
        vencidas_scope.where(result: "Vencido (Aprobado)")

      vencidas_rechazadas_scope =
        vencidas_scope.where(result: "Vencido (Rechazado)")

      counts[:inspeccion_proxima]           = proximas_scope.count
      counts[:inspeccion_rechazada]         = rechazadas_scope.count
      counts[:inspeccion_vencida_aprobada]  = vencidas_aprobadas_scope.count
      counts[:inspeccion_vencida_rechazada] = vencidas_rechazadas_scope.count

      notifications += Notification.where(notification_type: :inspeccion_proxima)           if counts[:inspeccion_proxima]           > 0
      notifications += Notification.where(notification_type: :inspeccion_rechazada)         if counts[:inspeccion_rechazada]         > 0
      notifications += Notification.where(notification_type: :inspeccion_vencida_aprobada)  if counts[:inspeccion_vencida_aprobada]  > 0
      notifications += Notification.where(notification_type: :inspeccion_vencida_rechazada) if counts[:inspeccion_vencida_rechazada] > 0
    end

    [notifications.uniq, counts]
  end

end