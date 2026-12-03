require "json"
require "csv"

SIMULAR = ENV["SIMULAR"] != "0"
FORZAR  = ENV["FORZAR"] == "1"
CARPETA = ENV["CARPETA"].to_s
raise "Indica CARPETA=log/nch2840_..._EJECUCION" if CARPETA.empty?
carpeta  = Pathname.new(CARPETA).absolute? ? Pathname.new(CARPETA) : Rails.root.join(CARPETA)
stamp    = carpeta.basename.to_s[/nch2840_(\d{8}_\d{6})_EJECUCION/, 1] or raise "La carpeta no es de una EJECUCION"
limite   = Time.zone.strptime(stamp, "%Y%m%d_%H%M%S") + 15.minutes
respaldo = JSON.parse(File.read(carpeta.join("4_respaldo_antes.json")))
reglas   = CSV.read(carpeta.join("1_reglas.csv"), col_sep: ";", headers: true, encoding: "bom|utf-8")

OUT_DIR = Rails.root.join("log", "nch2840_revertir_#{Time.current.strftime('%Y%m%d_%H%M%S')}_#{SIMULAR ? 'SIMULACION' : 'EJECUCION'}")
FileUtils.mkdir_p(OUT_DIR)

modelos = {
  "rules" => Rule, "revision_colors" => RevisionColor, "revision_nulls" => RevisionNull,
  "revision_comments" => RevisionComment, "revision_photos" => RevisionPhoto
}
grupo_eliminada = reglas.select { |r| r["accion"] == "ELIMINAR" }.to_h { |r| [r["rule_id"].to_i, r["grupo"].to_i] }
creadas         = reglas.select { |r| r["accion"] == "CREAR" }.map { |r| [r["rule_id"].to_i, r["grupo"].to_i, r["code_despues"], r["texto_despues"]] }

log      = []
estado   = []
conflict = []
error    = nil

entradas = respaldo.uniq { |e| [e["tabla"], e["id"]] }

begin
  ActiveRecord::Base.transaction do
    creadas.each do |id, g, code, point|
      r = Rule.find_by(id: id)
      next unless r
      unless r.code == code && r.point == point
        raise "La regla creada #{id} ya no es #{code}; revisar a mano"
      end
      usos = RevisionColor.all.count { |rc| Array(rc.codes).zip(Array(rc.points)).include?([code, point]) }
      conflict << ["rules", id, "", "#{usos} revision_colors usan el 9.2.11.2 creado; quedan sin regla"] if usos > 0
      estado << { tabla: "rules", id: r.id, actual: r.attributes }
      log << ["rules", id, "ELIMINAR_CREADA", r.attributes.to_json, ""]
      r.destroy!
    end

    entradas.each do |e|
      modelo = modelos.fetch(e["tabla"])
      antes  = e["antes"]
      rec    = modelo.find_by(id: e["id"])

      if rec.nil?
        r = modelo.new(antes)
        r.save!(validate: false)
        if e["tabla"] == "rules"
          g = grupo_eliminada[e["id"]] or raise "No se sabe el grupo de la regla #{e['id']}"
          Group.find(g).rules << r unless Group.find(g).rules.where(id: r.id).exists?
        end
        log << [e["tabla"], e["id"], "RECREAR", "", antes.to_json]
        next
      end

      if rec.respond_to?(:updated_at) && rec.updated_at && rec.updated_at > limite && !FORZAR
        conflict << [e["tabla"], e["id"], rec.updated_at, "Modificado despues de la migracion; no se restauro (usa FORZAR=1 para restaurar igual)"]
        log << [e["tabla"], e["id"], "CONFLICTO_OMITIDO", rec.attributes.to_json, antes.to_json]
        next
      end

      estado << { tabla: e["tabla"], id: rec.id, actual: rec.attributes }
      cambios = antes.except("id").reject { |k, v| rec.attributes[k].as_json == v }
      next if cambios.empty?
      rec.assign_attributes(cambios)
      rec.save!(validate: false, touch: false)
      log << [e["tabla"], e["id"], "RESTAURAR", estado.last[:actual].slice(*cambios.keys).to_json, cambios.to_json]
    end

    raise ActiveRecord::Rollback if SIMULAR
  end
rescue => ex
  error = ex
end

bom = "﻿"
File.write(OUT_DIR.join("1_cambios.csv"), bom + CSV.generate(col_sep: ";") { |c| c << %w[tabla id accion estado_actual valor_restaurado]; log.each { |r| c << r } })
File.write(OUT_DIR.join("2_conflictos.csv"), bom + CSV.generate(col_sep: ";") { |c| c << %w[tabla id updated_at detalle]; conflict.each { |r| c << r } })
File.write(OUT_DIR.join("3_estado_antes_de_revertir.json"), JSON.pretty_generate(estado))

resumen = [
  "Modo: #{SIMULAR ? 'SIMULACION (no se guardo nada)' : 'EJECUCION'}#{FORZAR ? ' FORZADO' : ''}",
  "Revierte: #{carpeta}",
  "Limite de conflicto: #{limite}",
  "Resultado: #{error ? "ERROR, todo revertido: #{error.class}: #{error.message}" : 'OK'}",
  "Acciones: #{log.group_by { |r| [r[0], r[2]] }.transform_values(&:size)}",
  "Conflictos: #{conflict.size}",
  "Archivos: #{OUT_DIR}"
]
File.write(OUT_DIR.join("0_resumen.txt"), resumen.join("\n") + (error ? "\n\n#{error.backtrace.first(15).join("\n")}" : ""))
puts resumen
