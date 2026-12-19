"""Reglas del proceso de prácticas laborales.

habilitado -> preferencia -> asignado -> docs_inicio -> memo_inicio -> en_practica -> cierre
-> memo_fin -> finalizado. La ayudantía de cátedra va de habilitado a ayudantia y memo_fin.
"""
from datetime import timedelta

from django.contrib import messages
from django.db import DatabaseError, transaction
from django.db.models import Q
from django.shortcuts import redirect
from django.utils import timezone

from .models import ActividadPlan, Documento, Feriado, Practica, RequisitoCarrera
from .utils import entero, falta_esquema, hoy, msg_bd, notificar, periodo_seleccionado

MAX_PDF = 5 * 1024 * 1024
DOCS_INICIO = ['anexo1', 'anexo2', 'anexo3', 'solicitud']
DOCS_CIERRE = ['documento_tecnico', 'informe_final']
DOCUMENTOS = {
    'anexo1': 'Anexo 1: Solicitud de prácticas laborales',
    'anexo2': 'Anexo 2: Cuaderno y planificación de actividades',
    'anexo3': 'Anexo 3: Carta de entendimiento',
    'solicitud': 'Solicitud de autorización',
    'informe_mensual': 'Informe mensual',
    'documento_tecnico': 'Documento técnico',
    'informe_final': 'Informe final de prácticas',
    'ayudantia': 'Certificación de ayudantía de cátedra',
}
ETAPAS = [  # (nombre en pantalla, estados en los que esa etapa está en curso)
    ('Lugar', {'habilitado', 'preferencia'}), ('Documentos', {'asignado'}),
    ('Resolución de inicio', {'docs_inicio', 'memo_inicio'}), ('Prácticas', {'en_practica'}),
    ('Resolución de fin', {'cierre', 'memo_fin'}),
]
ETAPAS_AYUDANTIA = [('Certificación', {'ayudantia'}), ('Resolución de reconocimiento', {'memo_fin'})]
TUTORIA = ('tutor_academico', 'coord_area')  # el coordinador de área puede suplir a la tutora


class Aviso(Exception):
    """Error de validación que se muestra al usuario."""


def procesar(request, acciones):
    """Ejecuta la acción enviada, deja el mensaje y vuelve a la misma página."""
    accion = acciones.get((request.POST.get('action') or '').strip())
    try:
        if not accion:
            raise Aviso('Acción no válida.')
        with transaction.atomic():
            mensaje = accion(request)
        messages.success(request, mensaje)
    except Aviso as exc:
        messages.error(request, str(exc))
    except DatabaseError as exc:
        if falta_esquema(exc):
            raise
        messages.error(request, msg_bd(exc))
    return redirect(request.get_full_path())


def avisar(usuario, evento, asunto, cuerpo, periodo_id):
    """Correo al usuario cuando la operación ya quedó guardada."""
    if usuario:
        transaction.on_commit(lambda: notificar(usuario, evento, asunto, f'Hola {usuario.nombres}, {cuerpo}', periodo_id))


def texto(request, campo, nombre, minimo=1, maximo=2000):
    valor = (request.POST.get(campo) or '').strip()
    if len(valor) < minimo:
        raise Aviso(f'{nombre}: escribe al menos {minimo} caracteres.' if minimo > 1 else f'{nombre}: es un dato obligatorio.')
    if len(valor) > maximo:
        raise Aviso(f'{nombre}: no puede superar {maximo} caracteres.')
    return valor


def leer_pdf(archivo):
    """(nombre, bytes) de un PDF subido, ya validado."""
    if not archivo:
        raise Aviso('Selecciona el archivo PDF.')
    if archivo.size > MAX_PDF:
        raise Aviso('El archivo supera el tamaño máximo de 5 MB.')
    datos = archivo.read()
    if not datos.startswith(b'%PDF'):
        raise Aviso('El archivo debe estar en formato PDF.')
    return archivo.name[-200:], datos


# ---------------------------------------------------------------------
# Expedientes
# ---------------------------------------------------------------------
def requisito(carrera_id):
    return RequisitoCarrera.objects.filter(carrera_id=carrera_id).first() or RequisitoCarrera(carrera_id=carrera_id)


def visibles(request, cualquier_periodo=False):
    """Expedientes que el usuario puede ver en el período elegido."""
    u = request.usuario_actual
    qs = Practica.objects.select_related(
        'carrera', 'estudiante', 'empresa', 'convenio', 'tutor_laboral', 'asignado_por', 'pref_empresa',
        'memo_inicio', 'memo_fin', 'periodo')
    if not cualquier_periodo:
        qs = qs.filter(periodo=periodo_seleccionado(request))
    if u.rol == 'coordinador':
        return qs
    qs = qs.filter(enviado_en__isnull=False)
    if u.rol in TUTORIA:
        return qs
    if u.rol == 'tutor_laboral':
        return qs.filter(tutor_laboral=u).exclude(estado='retirado')
    if u.rol == 'estudiante':
        return qs.filter(Q(estudiante=u) | Q(estudiante__isnull=True, cedula=u.cedula))
    return qs.none()


def practica_de(request, pk, *estados):
    """Expediente del período elegido, bloqueado para modificarlo y en uno de los estados dados."""
    pk = entero(pk, 0)
    # Se bloquea antes de leerlo, por si otra persona lo está cambiando a la vez.
    list(Practica.objects.select_for_update().filter(pk=pk).values_list('pk'))
    p = visibles(request).filter(pk=pk).first()
    if not p:
        raise Aviso('El expediente no existe en el período elegido.')
    if estados and p.estado not in estados:
        raise Aviso(f'La acción no corresponde al estado actual del expediente ({p.get_estado_display()}).')
    return p


def practica_estudiante(request):
    """Expediente del estudiante en el período elegido; lo enlaza a su cuenta por la cédula."""
    p = visibles(request).first()
    if p and not p.estudiante_id:
        Practica.objects.filter(pk=p.pk, estudiante__isnull=True).update(estudiante=request.usuario_actual)
        p.estudiante = request.usuario_actual
    return p


def cupos_usados(convenio_id, periodo_id, excluir=None):
    return (Practica.objects.filter(convenio_id=convenio_id, periodo_id=periodo_id)
            .exclude(estado='retirado').exclude(pk=excluir or 0).count())


def pasos(p):
    """Etapas del proceso para la línea de avance."""
    etapas = ETAPAS_AYUDANTIA if p.modalidad == 'ayudantia' else ETAPAS
    actual = next((i for i, (_, e) in enumerate(etapas) if p.estado in e), len(etapas) if p.estado == 'finalizado' else -1)
    return [{'n': i + 1, 'nombre': n, 'clase': 'done' if i < actual else ('now' if i == actual else '')}
            for i, (n, _) in enumerate(etapas)]


# ---------------------------------------------------------------------
# Planificación: 240 horas sin feriados ni días no laborables
# ---------------------------------------------------------------------
def generar_plan(p, desde, horas, actividades=()):
    """Crea los días de trabajo necesarios para cubrir las horas y actualiza la fecha de fin.

    actividades: textos ya escritos, que se conservan en el mismo orden."""
    feriados = set(Feriado.objects.filter(fecha__gte=desde).values_list('fecha', flat=True))
    dia, dias = desde, []
    while horas > 0:
        if (dia - p.fecha_inicio).days > 365:
            raise Aviso('Las prácticas deben completarse en un máximo de 12 meses: aumenta las horas diarias o los días.')
        if str(dia.isoweekday()) in p.dias_laborales and dia not in feriados:
            h = min(p.horas_diarias, horas)
            dias.append(ActividadPlan(practica=p, fecha=dia, horas=h,
                                      actividad=actividades[len(dias)] if len(dias) < len(actividades) else ''))
            horas -= h
        dia += timedelta(days=1)
    ActividadPlan.objects.filter(practica=p, fecha__gte=desde).delete()
    ActividadPlan.objects.bulk_create(dias)
    if dias:
        p.fecha_fin = dias[-1].fecha
    p.save(update_fields=['fecha_fin'])


def resumen_plan(p):
    """(días, horas planificadas, problemas) del plan de un expediente."""
    dias = list(p.plan.order_by('fecha'))
    feriados = dict(Feriado.objects.filter(fecha__in=[d.fecha for d in dias]).values_list('fecha', 'nombre'))
    cuenta = [d for d in dias if not p.reanudacion or d.fecha >= p.reanudacion]
    total = p.horas_reconocidas + sum(d.horas for d in cuenta)
    problemas = []
    for d in dias:
        d.feriado = feriados.get(d.fecha)
    for d in cuenta:
        if d.feriado:
            problemas.append(f'El {d.fecha:%d/%m/%Y} es feriado ({d.feriado}). Vuelve a generar los días.')
    if not dias:
        problemas.append('Aún no has generado los días de trabajo.')
    elif total != p.horas_totales:
        problemas.append(f'La planificación suma {total} horas y deben ser exactamente {p.horas_totales}.')
    if any(not d.actividad.strip() for d in dias):
        problemas.append('Faltan actividades por describir.')
    return dias, total, problemas


def horas_a_la_fecha(p):
    """Horas que según la planificación ya debieron cumplirse."""
    if p.estado in ('cierre', 'memo_fin', 'finalizado'):
        return p.horas_totales
    return p.horas_reconocidas + sum(d.horas for d in p.plan.all()
                                     if d.fecha <= hoy() and (not p.reanudacion or d.fecha >= p.reanudacion))


# ---------------------------------------------------------------------
# Documentos
# ---------------------------------------------------------------------
def nombre_documento(tipo, numero=1):
    return f'{DOCUMENTOS[tipo]} n.º {numero}' if tipo == 'informe_mensual' else DOCUMENTOS[tipo]


def informes_requeridos(p):
    """[(numero, desde, hasta)]: un informe por cada mes (30 días) en el que hay días de trabajo."""
    if not p.fecha_inicio:
        return []
    meses = sorted({(d.fecha - p.fecha_inicio).days // 30 for d in p.plan.all()})
    return [(n, p.fecha_inicio + timedelta(days=30 * m), p.fecha_inicio + timedelta(days=30 * m + 29))
            for n, m in enumerate(meses, 1)]


def documentos_actuales(p):
    """Última versión de cada documento: {(tipo, numero): Documento}."""
    return {(d.tipo, d.numero): d for d in p.documentos.defer('contenido').select_related('revisado_por').order_by('id')}


def lista_documentos(p):
    """Documentos que pide el proceso, con su última versión y si hoy se pueden subir."""
    actuales = documentos_actuales(p)
    if p.modalidad == 'ayudantia':
        claves = [('ayudantia', 1)]
    else:
        informes = {n: desde for n, desde, _ in informes_requeridos(p)}
        claves = [(t, 1) for t in DOCS_INICIO] + [('informe_mensual', n) for n in informes] + [(t, 1) for t in DOCS_CIERRE]
    salida = []
    for tipo, numero in claves:
        d = actuales.get((tipo, numero))
        if tipo in DOCS_INICIO:
            etapa, abierto, espera = 'Inicio', p.estado == 'asignado', 'Cuando se asigne tu lugar'
        elif tipo == 'informe_mensual':
            abre = informes[numero]
            etapa, abierto, espera = 'Seguimiento', p.estado == 'en_practica' and hoy() >= abre, f'Desde el {abre:%d/%m/%Y}'
        elif tipo == 'ayudantia':
            etapa, abierto, espera = 'Ayudantía', p.estado == 'ayudantia', ''
        elif tipo == 'informe_final':
            espera = f'Al completar las horas, el {p.fecha_fin:%d/%m/%Y}' if p.fecha_fin else 'Al completar las horas'
            etapa, abierto = 'Cierre', p.estado == 'en_practica' and hoy() >= p.fecha_fin
        else:
            etapa, abierto, espera = 'Cierre', p.estado == 'en_practica', 'Durante las prácticas'
        salida.append({'tipo': tipo, 'numero': numero, 'nombre': nombre_documento(tipo, numero), 'etapa': etapa, 'doc': d,
                       'puede_subir': abierto and (not d or d.estado != 'aprobado'), 'espera': espera})
    return salida


def avanzar(p):
    """Pasa a la siguiente etapa si ya están aprobados todos los documentos que pide la actual."""
    etapas = {'asignado': ('Inicio',), 'en_practica': ('Seguimiento', 'Cierre'), 'ayudantia': ('Ayudantía',)}.get(p.estado)
    if not etapas or p.imprevistos.exclude(estado='resuelto').exists():
        return
    pedidos = [d for d in lista_documentos(p) if d['etapa'] in etapas]
    if all(d['doc'] and d['doc'].estado == 'aprobado' for d in pedidos):
        # Si el memo ya existe (la coordinación devolvió un documento) no hace falta otro.
        p.estado = {'asignado': 'memo_inicio' if p.memo_inicio_id else 'docs_inicio',
                    'en_practica': 'memo_fin' if p.memo_fin_id else 'cierre', 'ayudantia': 'memo_fin'}[p.estado]
        p.save(update_fields=['estado'])


def rechazar_documento(p, d, observacion, usuario):
    d.estado, d.observacion, d.revisado_por, d.revisado_en = 'rechazado', observacion, usuario, timezone.now()
    d.save(update_fields=['estado', 'observacion', 'revisado_por', 'revisado_en'])
    avisar(p.estudiante, 'Documento por corregir', 'Debes corregir un documento de tus prácticas',
           f'tu documento "{nombre_documento(d.tipo, d.numero)}" necesita correcciones: {observacion}', p.periodo_id)


def retirar(p, motivo):
    p.estado, p.motivo_retiro = 'retirado', motivo
    p.save(update_fields=['estado', 'motivo_retiro'])
    avisar(p.estudiante, 'Retiro de prácticas', 'Fuiste retirado del listado de prácticas',
           f'quedaste fuera del listado de prácticas de este período. Motivo: {motivo}', p.periodo_id)


def guardar_documento(p, tipo, numero, archivo, horas=None):
    nombre, datos = leer_pdf(archivo)
    return Documento.objects.create(practica=p, tipo=tipo, numero=numero, horas=horas, nombre_archivo=nombre,
                                    contenido=datos, tamano_bytes=len(datos))


def documentos_pendientes(request):
    """Documentos que esperan la revisión del usuario."""
    rol = request.usuario_actual.rol
    qs = Documento.objects.filter(practica__in=visibles(request), estado='pendiente').exclude(practica__estado='retirado')
    if rol == 'tutor_academico':
        qs = qs.exclude(tipo__in=DOCS_CIERRE)
    elif rol == 'tutor_laboral':
        qs = qs.filter(tipo__in=DOCS_CIERRE)
    return qs
