extends Node
# ═══════════════════════════════════════════════════
# SIMULADOR DE BALANCE — Void Sentinel
#
# Juega partidas de verdad en headless, con el tiempo acelerado y una politica
# de compra programada, y apunta como acaban. NO es un modelo matematico del
# juego: monta `mundo.tscn` y deja correr los sistemas reales, para que los
# numeros no se separen del juego segun este evolucione.
#
# El balance real era el unico "?" grande del estado del proyecto: cuanto se
# tarda por ascension, de que se muere uno y si una politica de compra domina
# a las demas. Esto lo mide sin tener que jugarlo a mano.
#
#   godot --headless --path . tools/SimuladorBalance.tscn -- --partidas=5 --politica=bonus
#
# Argumentos (todos opcionales):
#   --partidas=N     cuantas partidas por politica (por defecto 3)
#   --politica=X     bonus | ataque | defensa | equilibrada | todas (por defecto todas)
#   --velocidad=N    aceleracion del tiempo (por defecto 5)
#   --tope=N         ascension a la que se corta la partida (por defecto 25)
#   --campana=N      modo campana: N partidas SEGUIDAS gastando los ecos ganados
#                    en mejoras permanentes del Nexo entre una y otra. Sin esto
#                    solo se mide la partida suelta, que en un idle es media
#                    verdad: el bucle real es partida -> gastar ecos -> partida
#                    mas fuerte.
#   --nexo_completo=1  antes de cada politica, compra en el Nexo todo lo que
#                    alcance el presupuesto (lo mas barato primero) y luego juega
#                    --partidas. No combinable con --campana.
#
# Deja `tools/balance/resultados.csv` con una fila por partida.
#
# ⚠ Toca user:// como cualquier partida: lanzalo con el guardado respaldado.
# ═══════════════════════════════════════════════════

const RUTA_MUNDO := "res://escenas/mundo.tscn"
const DIR_SALIDA := "res://tools/balance"
# Tope de reloj REAL por partida. A x15, 600 s cortaban partidas de ~9000 s de
# juego (asc 15-16) antes de que murieran: con el Nexo lleno sobrevive mucho mas.
const TIEMPO_MAX_PARTIDA_MS := 21600000
const SIN_LIMITE_MS := 4611686018427387904

# Tipos de atacante que se desglosan en el CSV, en orden fijo de columnas.
const TIPOS_DANO := ["basico", "tanque", "kamikaze", "sniper", "jefe"]

# Orden de compra de cada politica. Se compra lo primero que se pueda pagar,
# de arriba abajo, asi que el orden ES la estrategia.
const POLITICAS := {
	"bonus": [
		"energia_espectro", "energia_ascension", "interes_tasa", "interes_cap",
		"ecos_ascension", "salud", "recuperacion", "danio", "velocidad_ataque",
	],
	"ataque": [
		"danio", "velocidad_ataque", "disparo_critico", "multidisparo",
		"rebote", "salud", "energia_espectro",
	],
	"defensa": [
		"salud", "recuperacion", "escudo", "dureza_escudo", "blindaje",
		"rango_escaneo", "danio", "energia_espectro",
	],
	"equilibrada": [
		"danio", "salud", "energia_espectro", "velocidad_ataque", "recuperacion",
		"rango_escaneo", "interes_tasa", "disparo_critico", "escudo",
	],
	# Control del experimento del alcance (2026-10-08): mismas compras que
	# "ataque" pero metiendo el alcance en segundo lugar. Si esta llega mas
	# lejos que "ataque", la respuesta al dano a distancia existe y la decision
	# de comprarla tiene sentido; si empatan, el alcance no es la respuesta.
	"alcance": [
		"danio", "rango_escaneo", "velocidad_ataque", "disparo_critico",
		"multidisparo", "rebote", "salud", "energia_espectro",
	],
	# ── Candidatas a "como deberia jugarse" (2026-10-08) ──────────────────
	# `_comprar()` sube UN nivel de cada cosa que pueda pagar, de arriba abajo,
	# asi que la lista es sobre todo QUE entra en el build; el orden solo decide
	# quien cobra primero cuando falta energia. Con energia finita, un build
	# corto concentra y uno largo reparte.
	#
	# Lo que el build deberia tener, segun lo medido: dano (mata a los de
	# contacto antes de que lleguen, que es lo que te hace intocable), alcance
	# (lo unico que responde al que pega de lejos) y algo de economia (la unica
	# rama donde la progresion permanente compone).
	"recomendada": [
		"energia_espectro", "danio", "rango_escaneo", "velocidad_ataque",
		"multidisparo", "energia_ascension", "disparo_critico", "salud",
	],
	# La forma de jugar de Andres (bonus -> salud -> ataque) con la card nueva
	# metida antes del dano: su estilo sin tocar nada mas.
	"andres_alcance": [
		"energia_espectro", "energia_ascension", "interes_tasa", "interes_cap",
		"ecos_ascension", "salud", "recuperacion", "rango_escaneo",
		"danio", "velocidad_ataque",
	],
	# El extremo contrario: solo lo imprescindible. Si gana, el juego premia
	# concentrar y las listas largas son el error.
	"foco": [
		"energia_espectro", "danio", "rango_escaneo",
	],
}

var _partidas: int = 3
var _politicas: Array = []
var _velocidad: float = 5.0
var _tope_ascension: int = 25
# Nombre del CSV: permite lanzar varias politicas en paralelo sin pisarse.
var _salida: String = "resultados"
var _campana: int = 0
var _nexo_completo: bool = false
var _tiempo_max_ms: int = TIEMPO_MAX_PARTIDA_MS
# Lanzar las habilidades de la Forja en cuanto estan listas. Sin esto el
# simulador las compraba pero no las usaba nunca: su efecto no se medía.
var _habilidades: bool = false

var _filas: Array = []


func _ready() -> void:
	_leer_argumentos()
	print("═══ SIMULADOR DE BALANCE ═══")
	print("%d partidas por politica, hasta ascension %d, a x%.0f\n"
		% [_partidas, _tope_ascension, _velocidad])
	if _nexo_completo and _campana > 0:
		push_error("--nexo_completo y --campana no se pueden combinar: la campana reinicia el Nexo")
		get_tree().quit(1)
		return

	for politica in _politicas:
		if _campana > 0:
			await _jugar_campana(politica)
		else:
			if _nexo_completo:
				_preparar_nexo_completo()
			for i in _partidas:
				var fila: Dictionary = await _jugar_partida(politica, i + 1)
				_filas.append(fila)
				print("  %-12s #%d -> asc %d, %s, %.0fs de juego"
					% [politica, i + 1, fila["ascension"], fila["causa"], fila["segundos"]])

	_escribir_csv()
	_resumen()
	get_tree().quit(0)


func _leer_argumentos() -> void:
	var politica := "todas"
	for arg in OS.get_cmdline_user_args():
		var partes := arg.split("=")
		if partes.size() != 2:
			continue
		match partes[0]:
			"--partidas":  _partidas = maxi(1, int(partes[1]))
			"--politica":  politica = partes[1]
			"--velocidad": _velocidad = maxf(1.0, float(partes[1]))
			"--tope":      _tope_ascension = maxi(1, int(partes[1]))
			"--salida":    _salida = partes[1]
			"--campana":   _campana = maxi(0, int(partes[1]))
			"--nexo_completo": _nexo_completo = partes[1] == "1"
			"--habilidades": _habilidades = partes[1] == "1"
			# 0 = sin limite de reloj: la partida solo acaba por muerte o por tope.
			"--tiempo_max_h": _tiempo_max_ms = int(float(partes[1]) * 3600000.0) if float(partes[1]) > 0 else SIN_LIMITE_MS
	_politicas = POLITICAS.keys() if politica == "todas" else [politica]


# ═══════════════════════════════════════════════════
# UNA PARTIDA
# ═══════════════════════════════════════════════════
func _jugar_partida(politica: String, numero: int) -> Dictionary:
	# Estado limpio: la partida anterior no puede condicionar a la siguiente.
	Economia.iniciar_partida()
	NexusStats.reiniciar_partida()
	MejoraManager.reiniciar_mejoras_inrun()

	# En un array porque las lambdas de GDScript capturan los locales POR VALOR:
	# con un String, la lambda escribia en su copia y aqui nunca llegaba la causa.
	var fin := [false, ""]
	var cb := func(c: String):
		if not fin[0]:
			fin[0] = true
			fin[1] = c
	Economia.juego_terminado.connect(cb)

	# Al morir, el juego pausa el arbol para el game over: si no se quita, la
	# siguiente partida arranca congelada y se queda en ascension 0.
	get_tree().paused = false

	var mundo: Node = load(RUTA_MUNDO).instantiate()
	add_child(mundo)
	await get_tree().process_frame

	Engine.time_scale = _velocidad
	var compras: int = 0
	var lanzadas: int = 0
	var t0 := Time.get_ticks_msec()
	var segundos_juego := 0.0
	var energia_total := 0.0
	var energia_previa := Economia.energia
	var ultima_asc: int = Economia.numero_ascension
	var t_ultimo_avance := Time.get_ticks_msec()

	while not fin[0] and Economia.numero_ascension < _tope_ascension:
		await get_tree().create_timer(0.25).timeout
		# Energia ganada (solo lo que sube, no lo que se gasta).
		if Economia.energia > energia_previa:
			energia_total += Economia.energia - energia_previa
		energia_previa = Economia.energia
		compras += _comprar(politica)
		if _habilidades:
			lanzadas += _lanzar_habilidades()
		# Cortafuegos: una partida que no avanza no puede comerse la tanda en
		# silencio. Se distingue "estancada" (la ascension no sube en 2 min) de
		# "tiempo agotado" (avanza, pero muy despacio).
		if Economia.numero_ascension != ultima_asc:
			ultima_asc = Economia.numero_ascension
			t_ultimo_avance = Time.get_ticks_msec()
		elif Time.get_ticks_msec() - t_ultimo_avance > 120000:
			fin[1] = "estancada"
			break
		if Time.get_ticks_msec() - t0 > _tiempo_max_ms:
			fin[1] = "tiempo agotado"
			break

	Engine.time_scale = 1.0
	# El reloj de juego sale del reloj real por la aceleracion: el temporizador
	# del bucle ya corre en tiempo de juego, multiplicarlo lo contaba dos veces.
	segundos_juego = float(Time.get_ticks_msec() - t0) / 1000.0 * _velocidad
	var causa: String = fin[1]
	if causa == "":
		causa = "tope alcanzado"
	var fila := {
		"politica": politica,
		"partida": numero,
		"ascension": Economia.numero_ascension,
		"causa": causa,
		"segundos": segundos_juego,
		"compras": compras,
		"energia_total": energia_total,
		"salud_final": NexusStats.salud_actual,
		"habilidades": lanzadas,
	}

	# Daño encajado por tipo de atacante. La columna `causa` solo dice quién
	# metió el ÚLTIMO golpe, y el sniper se lo lleva casi siempre por disparar
	# a distancia toda la oleada: sin este reparto no se sabe de dónde viene
	# el daño de verdad.
	var dano: Dictionary = NexusStats.dano_por_tipo.duplicate()
	var total_dano := 0.0
	for v in dano.values():
		total_dano += float(v)
	fila["dano_total"] = total_dano
	for tipo in TIPOS_DANO:
		fila["dano_" + tipo] = float(dano.get(tipo, 0.0))

	if Economia.juego_terminado.is_connected(cb):
		Economia.juego_terminado.disconnect(cb)
	mundo.queue_free()
	await get_tree().process_frame
	get_tree().paused = false
	return fila


# Compra lo primero de la lista que se pueda pagar. Devuelve cuantos niveles
# se compraron en esta pasada.
func _comprar(politica: String) -> int:
	var comprados := 0
	for id in POLITICAS[politica]:
		if MejoraManager.esta_bloqueada(id):
			continue
		if not MejoraManager.puede_comprar(id):
			continue
		comprados += MejoraManager.comprar_mejora(id, 1)
	return comprados


# Un jugador atento: lanza cada habilidad activa en cuanto sale de cooldown,
# pero solo si hay enemigos en pantalla (si no, se malgasta). No elige el
# momento óptimo, así que mide un suelo de lo que aportan, no el techo.
func _lanzar_habilidades() -> int:
	if get_tree().get_nodes_in_group("espectros").is_empty():
		return 0
	var n := 0
	for id in HabilidadManager.get_activas():
		if HabilidadEjecutor.activar(id):
			n += 1
	return n


# ═══════════════════════════════════════════════════
# CAMPANA: el bucle real del idle
# ═══════════════════════════════════════════════════
# Una partida suelta no dice como se juega esto de verdad: lo que hace avanzar
# es la cadena partida -> gastar los ecos en el Nexo -> partida mas fuerte. Aqui
# se encadenan N partidas desde cero (sin ecos ni niveles permanentes) para ver
# cuanto progresa cada politica, no solo hasta donde llega a la primera.
func _jugar_campana(politica: String) -> void:
	_preparar_campana()
	for i in _campana:
		var fila: Dictionary = await _jugar_partida(politica, i + 1)
		var comprado: int = _gastar_ecos(politica)
		var forja: int = _gastar_fragmentos(politica)
		fila["compras_nexo"] = comprado
		fila["compras_forja"] = forja
		fila["ecos"] = Economia.ecos
		fila["fragmentos"] = Economia.fragmentos
		_filas.append(fila)
		print("  %-12s partida %d -> asc %d, %s | Nexo +%d (quedan %d ecos), Forja +%d (quedan %d frag)"
			% [politica, i + 1, fila["ascension"], fila["causa"], comprado, Economia.ecos,
				forja, Economia.fragmentos])


# Campana limpia: sin ecos ni niveles permanentes heredados, para que las
# politicas se comparen desde el mismo punto de partida.
func _preparar_campana() -> void:
	Economia.ecos = 0
	Economia.fragmentos = 0
	for id in MejoraManager.mejoras.keys():
		MejoraManager.mejoras[id]["nivel_nexo"] = 0
	MejoraManager.reiniciar_mejoras_inrun()
	# La Forja también arranca de cero: solo la habilidad gratis desbloqueada.
	for id in HabilidadManager.habilidades.keys():
		var hab: Dictionary = HabilidadManager.habilidades[id]
		var gratis: bool = int(hab.get("coste_desbloqueo", 0)) <= 0
		hab["desbloqueada"] = gratis
		hab["activa"] = gratis
		for mid in hab.get("mejoras", {}).keys():
			hab["mejoras"][mid]["nivel"] = 0


# Nexo completo antes de cada politica (--nexo_completo=1): se regalan ecos y se
# compra todo lo que alcance, lo mas barato primero, antes de la primera partida.
# Asi todas las politicas arrancan con el mismo Nexo y solo cambia lo que compran
# dentro. No se puede llegar al maximo de todas: el coste escala ~1.09^nivel y
# `danio` costaria ~8e76 ecos, mas que cualquier int de Godot. El presupuesto
# marca hasta donde llega cada una. Las bloqueadas (Commander) no se compran.
const ECOS_NEXO_COMPLETO := 9000000000000000000
const TOPE_COSTE_NEXO := 9.0e18

func _preparar_nexo_completo() -> void:
	for id in MejoraManager.mejoras.keys():
		MejoraManager.mejoras[id]["nivel_nexo"] = 0
	Economia.ecos = ECOS_NEXO_COMPLETO

	var compradas := 0
	while true:
		var mejor := ""
		var mejor_coste := INF
		for id in MejoraManager.mejoras.keys():
			var data: Dictionary = MejoraManager.mejoras[id]
			if data.get("bloqueado", false) or data["nivel_nexo"] >= data["max_nivel"]:
				continue
			var coste := _coste_nexo_real(id)
			if coste < mejor_coste:
				mejor_coste = coste
				mejor = id
		if mejor == "" or mejor_coste > Economia.ecos:
			break
		Economia.gastar_ecos(int(mejor_coste))
		MejoraManager.subir_nivel_nexo(mejor)
		compradas += 1

	print("  Nexo completo: %d niveles comprados, sobran %d ecos (descartados)"
		% [compradas, Economia.ecos])
	Economia.ecos = 0
	MejoraManager.reiniciar_mejoras_inrun()


# Coste del siguiente nivel del Nexo en float, para no desbordar un int.
# Misma formula que MejoraManager.get_coste_nexo, sin truncar.
func _coste_nexo_real(id: String) -> float:
	var data: Dictionary = MejoraManager.mejoras[id]
	var coste := float(data["coste_base"]) * pow(MejoraManager._factor_coste(data), data["nivel_nexo"])
	return coste if coste < TOPE_COSTE_NEXO else INF


# Gasta los ecos en mejoras permanentes del Nexo siguiendo el mismo orden de la
# politica (los ids del Nexo y los de partida son los mismos). Compra mientras
# alcance. Devuelve cuantos niveles se compraron.
func _gastar_ecos(politica: String) -> int:
	var comprados := 0
	var sigue := true
	while sigue:
		sigue = false
		for id in POLITICAS[politica]:
			if not MejoraManager.mejoras.has(id):
				continue
			var coste: int = MejoraManager.get_coste_nexo(id)
			if coste <= 0 or Economia.ecos < coste:
				continue
			if not Economia.gastar_ecos(coste):
				continue
			MejoraManager.subir_nivel_nexo(id)
			comprados += 1
			sigue = true
	return comprados


# Gasta los fragmentos en la Forja: primero desbloquea habilidades, luego sube
# sus mejoras. Los fragmentos se ganaban y no se usaban, asi que el bucle que
# median las campanas estaba incompleto.
#
# Cada politica tira a su rama: ataque compra ofensivas, defensa defensivas, y
# bonus/equilibrada lo mas barato que haya. Devuelve cuantas compras hizo.
func _gastar_fragmentos(politica: String) -> int:
	var preferido := ""
	match politica:
		"ataque":  preferido = "ofensiva"
		"defensa": preferido = "defensiva"

	var compras := 0
	var sigue := true
	while sigue:
		sigue = false
		# Desbloquear: primero las de la rama preferida, de menor coste a mayor.
		var candidatas: Array = []
		for id in HabilidadManager.habilidades.keys():
			var hab: Dictionary = HabilidadManager.habilidades[id]
			if hab.get("desbloqueada", false):
				continue
			var coste: int = int(hab.get("coste_desbloqueo", 0))
			if coste > Economia.fragmentos:
				continue
			var penalizacion: int = 0 if (preferido == "" or hab.get("tipo", "") == preferido) else 100000
			candidatas.append([coste + penalizacion, id])
		candidatas.sort()
		if not candidatas.is_empty():
			if HabilidadManager.desbloquear(candidatas[0][1]):
				compras += 1
				sigue = true
				continue

		# Mejorar lo ya desbloqueado, siempre la linea mas barata que alcance.
		var mejor: Array = []
		for id in HabilidadManager.habilidades.keys():
			var hab: Dictionary = HabilidadManager.habilidades[id]
			if not hab.get("desbloqueada", false):
				continue
			for mid in hab.get("mejoras", {}).keys():
				var m: Dictionary = hab["mejoras"][mid]
				if int(m.get("nivel", 0)) >= int(m.get("max_nivel", 0)):
					continue
				var c: int = HabilidadManager.get_coste_mejora(id, mid)
				if c <= 0 or c > Economia.fragmentos:
					continue
				if mejor.is_empty() or c < mejor[0]:
					mejor = [c, id, mid]
		if not mejor.is_empty() and HabilidadManager.mejorar(mejor[1], mejor[2]):
			compras += 1
			sigue = true
	return compras


# ═══════════════════════════════════════════════════
# SALIDA
# ═══════════════════════════════════════════════════
func _escribir_csv() -> void:
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(DIR_SALIDA))
	var ruta := "%s/%s.csv" % [DIR_SALIDA, _salida]
	var f := FileAccess.open(ruta, FileAccess.WRITE)
	if not f:
		print("No se pudo escribir ", ruta)
		return
	var cabecera := "politica,partida,ascension,causa,segundos,compras,energia_total,salud_final,compras_nexo,ecos,compras_forja,fragmentos,dano_total"
	for tipo in TIPOS_DANO:
		cabecera += ",dano_" + tipo
	cabecera += ",habilidades"
	f.store_line(cabecera)
	for fila in _filas:
		var linea := "%s,%d,%d,%s,%.0f,%d,%.0f,%.0f,%d,%d,%d,%d,%.0f" % [
			fila["politica"], fila["partida"], fila["ascension"], fila["causa"],
			fila["segundos"], fila["compras"], fila["energia_total"], fila["salud_final"],
			fila.get("compras_nexo", 0), fila.get("ecos", 0),
			fila.get("compras_forja", 0), fila.get("fragmentos", 0),
			fila.get("dano_total", 0.0),
		]
		for tipo in TIPOS_DANO:
			linea += ",%.0f" % fila.get("dano_" + tipo, 0.0)
		linea += ",%d" % fila.get("habilidades", 0)
		f.store_line(linea)
	f.close()
	print("\nCSV en ", ProjectSettings.globalize_path(ruta))


func _resumen() -> void:
	print("\n── Resumen por politica")
	for politica in _politicas:
		var suyas := _filas.filter(func(f): return f["politica"] == politica)
		if suyas.is_empty():
			continue
		var asc := 0.0
		var seg := 0.0
		var causas := {}
		for f in suyas:
			asc += f["ascension"]
			seg += f["segundos"]
			causas[f["causa"]] = causas.get(f["causa"], 0) + 1
		print("   %-12s ascension media %.1f, %.0fs de juego, causas: %s"
			% [politica, asc / suyas.size(), seg / suyas.size(), causas])

		# Reparto del daño encajado. La columna `causa` solo dice quien metio el
		# ultimo golpe; esto dice de donde vino el dano.
		var total := 0.0
		var por_tipo := {}
		for tipo in TIPOS_DANO:
			var s := 0.0
			for f in suyas:
				s += float(f.get("dano_" + tipo, 0.0))
			por_tipo[tipo] = s
			total += s
		if total > 0.0:
			var partes: Array[String] = []
			for tipo in TIPOS_DANO:
				partes.append("%s %d%%" % [tipo, round(100.0 * por_tipo[tipo] / total)])
			print("                dano encajado: %s" % ", ".join(partes))
	print("\nOjo: son partidas reales aceleradas. Si una politica gana por mucho,")
	print("es que esa rama domina y las demas decisiones pesan poco.")
