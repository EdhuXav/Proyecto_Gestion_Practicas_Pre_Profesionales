"""Documentos PDF del proceso (sin librerías externas): varias páginas, párrafos, tablas y firmas."""
from django.utils import timezone

from .flujo import DOCS_CIERRE, DOCS_INICIO, DOCUMENTOS, requisito, resumen_plan

ANCHO, ALTO, MARGEN = 595, 842, 56
DIAS = ['', 'Lunes', 'Martes', 'Miércoles', 'Jueves', 'Viernes', 'Sábado', 'Domingo']
MESES = ['enero', 'febrero', 'marzo', 'abril', 'mayo', 'junio', 'julio', 'agosto',
         'septiembre', 'octubre', 'noviembre', 'diciembre']


def fecha_larga(d):
    return f'{d.day} de {MESES[d.month - 1]} de {d.year}'


def _partir(texto, tam, ancho):
    """Divide un texto en líneas que caben en el ancho (Helvetica: ~0,52 del tamaño por letra)."""
    maximo, lineas = max(4, int(ancho / (tam * .52))), []
    for parrafo in str(texto).split('\n'):
        linea = ''
        for palabra in parrafo.split():
            while len(palabra) > maximo:
                if linea:
                    lineas.append(linea)
                    linea = ''
                lineas.append(palabra[:maximo])
                palabra = palabra[maximo:]
            if linea and len(linea) + len(palabra) + 1 > maximo:
                lineas.append(linea)
                linea = palabra
            else:
                linea = f'{linea} {palabra}'.strip()
        lineas.append(linea)
    return lineas


class Pdf:
    def __init__(self, titulo):
        self.paginas = []
        self._nueva()
        self.texto('UNIVERSIDAD TÉCNICA ESTATAL DE QUEVEDO', 12, True)
        self.texto('Sistema de Gestión de Prácticas Preprofesionales (SIGPP)', 9)
        self.y -= 10
        self.texto(titulo.upper(), 13, True)
        self.y -= 6

    def _nueva(self):
        self.paginas.append([])
        self.y = ALTO - MARGEN

    def _cabe(self, alto):
        if self.y - alto < MARGEN:
            self._nueva()

    def _poner(self, x, y, tam, negrita, texto):
        b = str(texto).encode('cp1252', 'replace').replace(b'\\', b'\\\\').replace(b'(', b'\\(').replace(b')', b'\\)')
        self.paginas[-1].append(b'BT /F%d %d Tf %d %d Td (%s) Tj ET' % (2 if negrita else 1, tam, x, y, b))

    def _raya(self, x1, x2, y):
        self.paginas[-1].append(b'.5 w %d %d m %d %d l S' % (x1, y, x2, y))

    def texto(self, texto, tam=10, negrita=False):
        for linea in _partir(texto, tam, ANCHO - 2 * MARGEN):
            self._cabe(tam + 5)
            self.y -= tam + 5
            self._poner(MARGEN, self.y, tam, negrita, linea)

    def seccion(self, texto):
        self._cabe(50)
        self.y -= 8
        self.texto(texto, 11, True)

    def datos(self, pares):
        for k, v in pares:
            self.texto(f'{k}: {v}')

    def tabla(self, cabecera, filas, anchos, tam=8):
        total = ANCHO - 2 * MARGEN
        anchos = [a * total / sum(anchos) for a in anchos]
        self.y -= 6
        for i, fila in enumerate([cabecera, *filas]):
            celdas = [_partir(c, tam, a - 6) for c, a in zip(fila, anchos)]
            alto = max(len(c) for c in celdas) * (tam + 3) + 5
            self._cabe(alto)
            x = MARGEN
            for lineas, a in zip(celdas, anchos):
                for n, linea in enumerate(lineas):
                    self._poner(x + 3, self.y - (n + 1) * (tam + 3), tam, i == 0, linea)
                x += a
            self.y -= alto
            self._raya(MARGEN, ANCHO - MARGEN, self.y)

    def firmas(self, personas):
        for i in range(0, len(personas), 2):
            self._cabe(95)
            self.y -= 60
            for j, (nombre, cargo) in enumerate(personas[i:i + 2]):
                x = MARGEN + j * 250
                self._raya(x, x + 200, self.y)
                self._poner(x, self.y - 13, 9, True, nombre)
                self._poner(x, self.y - 25, 9, False, cargo)
            self.y -= 25

    def bytes(self):
        n = len(self.paginas)
        objs = [b'<< /Type /Catalog /Pages 2 0 R >>',
                b'<< /Type /Pages /Kids [%s] /Count %d >>' % (b' '.join(b'%d 0 R' % (5 + 2 * i) for i in range(n)), n),
                b'<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>',
                b'<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica-Bold /Encoding /WinAnsiEncoding >>']
        for i, partes in enumerate(self.paginas):
            c = b'\n'.join(partes + [b'BT /F1 8 Tf %d 30 Td (%d / %d) Tj ET' % (ANCHO - MARGEN - 20, i + 1, n)])
            objs.append(b'<< /Type /Page /Parent 2 0 R /MediaBox [0 0 %d %d] /Contents %d 0 R '
                        b'/Resources << /Font << /F1 3 0 R /F2 4 0 R >> >> >>' % (ANCHO, ALTO, 6 + 2 * i))
            objs.append(b'<< /Length %d >>\nstream\n%s\nendstream' % (len(c), c))
        out, pos = b'%PDF-1.4\n', []
        for i, o in enumerate(objs, 1):
            pos.append(len(out))
            out += b'%d 0 obj\n%s\nendobj\n' % (i, o)
        xref = len(out)
        out += b'xref\n0 %d\n0000000000 65535 f \n' % (len(objs) + 1) + b''.join(b'%010d 00000 n \n' % p for p in pos)
        return out + b'trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF' % (len(objs) + 1, xref)


def _nombre(u):
    return f'{u.nombres} {u.apellidos}' if u else ''


def _datos_estudiante(p):
    return [('Estudiante', f'{p.nombres} {p.apellidos}'), ('Cédula', p.cedula), ('Carrera', p.carrera.nombre),
            ('Semestre', p.semestre), ('Período académico', p.periodo.nombre)]


def _datos_lugar(p):
    if p.modalidad == 'ayudantia':
        return [('Modalidad', 'Ayudantía de cátedra'), ('Horas reconocidas', p.horas_totales)]
    return [('Institución', p.empresa.nombre), ('Dirección', p.empresa.direccion or p.empresa.ciudad),
            ('Tutor laboral', _nombre(p.tutor_laboral)),
            ('Fecha de inicio', f'{p.fecha_inicio:%d/%m/%Y}'),
            ('Fecha de fin', f'{p.fecha_fin:%d/%m/%Y}' if p.fecha_fin else 'Según la planificación'),
            ('Total de horas', p.horas_totales)]


def anexo(p, tipo):
    """Anexos de inicio con los datos del expediente, listos para imprimir y firmar."""
    pdf = Pdf(DOCUMENTOS[tipo])
    pdf.texto(f'Quevedo, {fecha_larga(timezone.localdate())}')
    pdf.seccion('Datos del estudiante')
    pdf.datos(_datos_estudiante(p))
    pdf.seccion('Lugar de prácticas')
    pdf.datos(_datos_lugar(p))
    estudiante = (f'{p.nombres} {p.apellidos}', 'Estudiante')
    tutora = (_nombre(p.asignado_por), 'Tutoría de prácticas laborales')
    if tipo == 'anexo1':
        pdf.seccion('Solicitud')
        pdf.texto(f'Solicito realizar mis prácticas laborales en la institución indicada, por un total de {p.horas_totales} '
                  'horas, y me comprometo a cumplir el reglamento y a entregar la documentación requerida.')
        pdf.firmas([estudiante])
    elif tipo == 'anexo2':
        dias, total, _ = resumen_plan(p)
        pdf.seccion('Horario')
        pdf.texto(f'{", ".join(DIAS[int(d)] for d in p.dias_laborales)}, desde las {p.hora_entrada:%H:%M}, '
                  f'{p.horas_diarias} horas diarias.')
        pdf.seccion('Planificación de actividades')
        pdf.tabla(['N.º', 'Fecha', 'Día', 'Horas', 'Actividad'],
                  [[i, f'{d.fecha:%d/%m/%Y}', DIAS[d.fecha.isoweekday()], d.horas, d.actividad] for i, d in enumerate(dias, 1)],
                  [6, 13, 12, 8, 61])
        pdf.texto(f'Total: {total} horas', 10, True)
        pdf.firmas([estudiante, tutora, ('', 'Coordinación de Carrera'), ('', 'Coordinación de prácticas laborales')])
    elif tipo == 'anexo3':
        pdf.seccion('Entendimiento')
        pdf.texto('La Facultad y la institución receptora acuerdan facilitar al estudiante la información y los requerimientos '
                  'necesarios para desarrollar su trabajo, y dar seguimiento al cumplimiento de las horas planificadas.')
        pdf.firmas([('', 'Decano/a de la Facultad'), tutora])
    else:
        pdf.seccion('Autorización')
        pdf.texto('Se solicita autorizar al estudiante el inicio de sus prácticas laborales en la institución indicada.')
        pdf.firmas([estudiante, ('', 'Coordinación de Carrera')])
    return pdf.bytes()


def memo_pdf(m, practicas):
    fin = m.tipo == 'fin'
    pdf = Pdf(f'Memo {m.numero}')
    pdf.datos([('Fecha', fecha_larga(m.fecha)), ('Para', 'Coordinación de Carrera'), ('De', _nombre(m.emitido_por)),
               ('Asunto', 'Culminación de prácticas laborales' if fin else 'Inicio de prácticas laborales')])
    pdf.y -= 6
    pdf.texto('Los siguientes estudiantes culminaron sus prácticas laborales en la institución indicada y entregaron los '
              'documentos finales aprobados.' if fin else
              'Los siguientes estudiantes entregaron la documentación aprobada para iniciar sus prácticas laborales.')
    pdf.tabla(['N.º', 'Estudiante', 'Cédula', 'Institución', 'Inicio', 'Fin', 'Horas'],
              [[i, str(p), p.cedula, p.lugar, f'{p.fecha_inicio:%d/%m/%Y}', f'{p.fecha_fin:%d/%m/%Y}', p.horas_totales]
               for i, p in enumerate(practicas, 1)], [6, 26, 14, 24, 13, 13, 8])
    pdf.firmas([(_nombre(m.emitido_por), m.emitido_por.get_rol_display())])
    return pdf.bytes()


def resolucion_pdf(r):
    p = r.practica
    pdf = Pdf(f'Resolución {r.numero}')
    pdf.texto(f'Quevedo, {fecha_larga(r.fecha)}')
    pdf.seccion('Datos del expediente')
    pdf.datos(_datos_estudiante(p) + _datos_lugar(p))
    memo = p.memo_fin if r.tipo == 'fin' else p.memo_inicio
    if memo:
        pdf.datos([('Memo', f'{memo.numero} del {memo.fecha:%d/%m/%Y}')])
    pdf.seccion('Resuelve')
    if p.modalidad == 'ayudantia':
        pdf.texto(f'Reconocer las horas de ayudantía de cátedra como cumplimiento de las {p.horas_totales} horas de prácticas '
                  'laborales, requisito de titulación del estudiante.')
    elif r.tipo == 'inicio':
        pdf.texto('Autorizar el inicio de las prácticas laborales del estudiante en la institución y fechas indicadas.')
    else:
        pdf.texto(f'Aprobar el informe final y dar por concluidas las prácticas laborales del estudiante, con {p.horas_totales} '
                  'horas cumplidas, como requisito de titulación.')
    pdf.seccion('Anexos')
    for t in ['ayudantia'] if p.modalidad == 'ayudantia' else (DOCS_INICIO if r.tipo == 'inicio' else DOCS_CIERRE):
        pdf.texto(f'- {DOCUMENTOS[t]}')
    pdf.firmas([(_nombre(r.emitida_por), f'Coordinación de Carrera {requisito(p.carrera_id).siglas}'.strip())])
    return pdf.bytes()
