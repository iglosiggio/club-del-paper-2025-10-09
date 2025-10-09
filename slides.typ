#import "@preview/diatypst:0.7.1": *
#import "@preview/cetz:0.4.2": canvas, draw
#import "@preview/cetz-plot:0.1.3": *
#import "@preview/fletcher:0.5.8" as fletcher: diagram, node, edge

#show: slides.with(
  title: "Inline Caching",
  subtitle: "¿El corazón de un runtime eficiente?",
  date: "2025-10-09",
  authors: ("mega (Ignacio Losiggio)"),
  toc: false,
  count: "number",
)

== `whoami`

- Me llamo Ignacio Esteban Losiggio, me dicen _mega_.
- #link("https://t.me/soymega")[\@soymega] en Telegram.
- Trabajé dos años en Onapsis haciendo análisis de código:
  - Análisis estático de SQLScript (Lenguaje de SAP HANA).
  - Análisis dinámico de JavaScript (En entornos SAP HANA).
  - Análisis dinámico de APEX (Lenguaje de Salesforce).
- El año pasado hice una pasantía con el equipo de Pharo.
  - Lo que presento acá es mi tema de tesis :)
    - #text(size: 9pt)[(En realidad es un review de las cosas que tuve que leer
      para empezar mi tesis)]

== Agenda

- Pequeño overview de la compilación Just-In-Time
- Inline Caching Monomórfico: Cubriendo el 95% de los casos
- Inline Caching Polimórfico: Cubriendo el 99% de los casos
- Spin-off 1: Compilación Adaptativa
- Spin-off 2: Quickening
- Spin-off 3: `invokedynamic` (Cachés definidas por el usuario)

= Inline Caching Monomórfico

== Compiladores JIT

La compilación _Just-In-Time_ elimina el *costo de interpretar* nuestros
programas. Al mismo tiempo permite aplicar optimizaciones clásicas (inlining,
common-subexpression-elimination, constant-propagation, etc)

- La mayoría de los lenguajes poseen una capa intermedia llamada _bytecode_.
- El *bytecode* es lo que se traduce a código nativo.
- El código nativo requiere más memoria (el bytecode es compacto).

#columns(2)[
  ```python
  def scaleWidth(v, f):
    v.setWidth(v.width * f)
  ```
  #colbreak()
  ```
  LOAD_FAST v
  LOAD_ATTR setWidth
  LOAD_FAST v
  LOAD_ATTR width
  LOAD_FAST f
  BINARY_OP *
  CALL 1
  POP_TOP
  RETURN_CONST None
  ```

]

== Inline Caching

\
#quote(attribution: [_"Efficient Implementation of the Smalltalk-80 System"_ - 1984])[
  [...] at a given point in code, the receiver is often the same class as the
  receiver at the same point when the code was last executed.]

- La mayoría de las invocaciones siempre llaman al mismo método.
- Un par _(clase, nombre-método)_ tiene un único método asociado.
- Si la clase es igual a la anterior entonces el método es igual al anterior.

#pagebreak()

Nos imaginamos a nuestro código así:

```js
let resetWidth = v => v.setWidth(1024);
```

Pero internamente parece esto:

```js
let resetWidth = v => {
  let currentClass = System.classOf(v);
  let method = System.lookup(currentClass, "setWidth");
  return System.invoke(method, v, [1024]);
}
```

#pagebreak()

En su forma más sencilla _inline-caching_ es realizar esta transformación:
```js
let method, previousClass;
let resetWidth = v => {
  let currentClass = System.classOf(v);
  if (currentClass !== previousClass) {
    previousClass = currentClass;
    method = System.lookup(currentClass, "setWidth");
  }
  return System.invoke(method, v, [1024]);
}
```

Esto tiene sentido en un sistema donde `lookup` es _caro_ y `classOf` es
_barato_. Lamentablemente el código resultante es más lento si en una invocación se
observan diferentes clases constantemente.

== Conclusiones

- Inline-Caching mejora la performance en un ~9%.
- Costo implementativo bajo.
- Las cosas que asume son ciertas en el 95% de los casos.
  - ¿Y en el 5% restante?

= Inline Caching Polimórfico

== Idea

De el 5% de las invocaciones observan más de una clase muy pocas son
extremadamente polimórficas. Recordar más de un par _(clase, método)_ nos
permite mantener muchas de las ventajas de hacer _inline caching_ sin aumentar
el costo implementativo de forma considerable.

#diagram(
  spacing: (0.5cm, -3mm),

  node((0,0), box(width: 2cm, [*Método*])),
  node((2,0), box(width: 3cm, [*PIC*])),
  node((4,0), box(width: 4cm, [*Métodos destino*])),

  node((0,1), box(width: 2cm, align(left)[`LOAD v`])),
  node((0,2), box(width: 2cm, align(left)[`CALL #area`])),
  edge("r,u,r", "-|>"),

  node((2,1), box(width: 3cm, align(left)[`if type = Rect`])),
  node((2,2), box(width: 3cm, align(left)[`  jmp Rect#area`])),
  edge("r,r", "-|>"),
  node((2,3), box(width: 3cm, align(left)[`if type = Circ`])),
  node((2,4), box(width: 3cm, align(left)[`  jmp Circ#area`])),
  edge("r,d,r", "-|>"),
  node((2,5), box(width: 3cm, align(left)[`jmp lookup`])),

  node((4,1), box(width: 4cm, align(left)[check `self` type])),
  node((4,2), box(width: 4cm, align(left)[return `w * h`])),
  node((4,4), box(width: 4cm, align(left)[check `self` type])),
  node((4,5), box(width: 4cm, align(left)[return `PI * r * r`])),
)

== Detalles

- En el código generado invocar una PIC es idéntico a una IC clásica.
  - Facilita la implementación.
- Cada _PIC_ tiene un costo de memoria considerable.
  - Por suerte son pocas :)
  - En ICs clásicas la validación se realiza en el _prólogo_ del método invocado. \
    Hay muchos menos métodos que invocaciones de métodos.
- Invocaciones que observan demasiado polimorfismo no se ven beneficiadas.

== Conclusiones

Las _PIC_ son la extensión más obvia al diseño original. En la evaluación
original proveen otra mejora de rendimiento del 10%. Su consumo de memoria se
vé limitado por su rareza, lo cual beneficia a la caché de instrucciones del
procesador.

Si los tipos observados dejan de ser relevantes la IC en cuestión puede
*revertirse* al estado inicial (`unlinked`). Lo mismo puede hacerse si el
sistema necesita más memoria de código.

= Recompilación adaptativa

== Idea

Sumando ICs clásicas y PIC el código generado no solo es más rápido sino que
acumula información de profiling. Utilizando esta información se pueden conocer
las clases observadas para una invocación en cuestión.

Si cursaron _"Ingeniería de Software"_ esto es muy similar al funcionamiento de
*LiveTyping*.

Haciendo uso de la información recolectada un optimizador puede recompilar el
código adaptándolo a las circunstancias actuales.

#quote(attribution: [_"Object, Message, and Performance: How they Coexist in Self"_ - 1992])[For object-oriented systems to be fast they must _pretend_ to send most messages instead of actually sending them.]

== Ejemplo

Supongamos que tenemos el siguiente código:
```js
let length = p => {
  let x = p.getX();
  let y = p.getY();
  let len2 = x * x + y * y;
  return len2.sqrt();
}
```

#pagebreak()

Al compilarse vamos a terminar con tres inline caches: `getX()`, `getY()` y
`sqrt()`. Luego de correr el programa un tiempo podríamos observar algo como
esto:

#align(center)[
  #table(
    columns: (auto, auto, auto, auto),
    table.header([], [`getX()`], [`getY()`], [`sqrt()`]),
    [class 0], [`Vec2`], [`Vec2`], [`Int32`],
    [method 0], [`Vec2#getX()`], [`Vec2#getY()`], [`native$sqrti(Int32)`],
    [class 1], [], [], [`Float32`],
    [method 1], [], [], [`native$sqrtf(Float32)`],
  )
]

#pagebreak()

Un compilador puede utilizar esta informacion para _inlinear_ la implementacion
de `getX()` y `getY()` o referenciarla de forma directa.

```js
let length = p => {
  let x = System.hasClass(p, Vec2) ? p.x : p.getX();
  let y = System.hasClass(p, Vec2) ? p.y : p.getY();
  let len2 = x * x + y * y;
  return System.hasClass(len2, Int32)   ? native$sqrti(tmp)
       : System.hasClass(len2, Float32) ? native$sqrtf(tmp)
       : len2.sqrt();
}
```

== Consideraciones

- Las observaciones para las que se optimizó el código pueden dejar de ser
  ciertas.
  - Cuando esto ocurre hay que _eventualmente_ recompilar el código en cuestión
- La técnica no ofrece grandes ventajas de performance _per-se_.
  - El _inlining_ y la información de tipos son cosas que mejoran la
    performance *si el optimizador las sabe tener en cuenta*.

== Conclusiones

SELF introdujo la recompilación con _type-feedback_ mostrando mejoras de
rendimiento un 1.7x (media geométrica).

La técnica sigue viva en V8, HotSpot y JSCore (entre otros). Lamentablemente el
costo de implementación hace que no sea tan común como el inline caching
clásico.

// Table A-3. Execution time comparison
#let data = (
  ([CecilComp], 1348,  953, 1144),
  ([CecilInt],  2035, 1085, 2026),
  ([Mango],     2423, 1526, 2292),
  ([DeltaBlue],  744,  210,  687),
  ([Richards],   922,  591,  693),
  ([Typeinf],   1448,  769, 1388),
  ([UI1],        716,  686,  645),
  ([UI3],        656,  528,  571),
  ([PrimMaker], 2520, 1227, 2279),
)

#canvas({
  draw.set-style(legend: (fill: white), barchart: (bar-width: .8, cluster-gap: 0))
  chart.barchart(mode: "clustered",
                 size: (9, auto),
                 label-key: 0,
                 value-key: (..range(1, 4)),
                 tick-step: 100,
                 data.slice(0, 3),
                 labels: ([SELF93 #text(size:7pt)[nofeedback]], [SELF93], [SELF91]),
                 horizontal: true,
                 legend: "inner-south-west",)
})

#pagebreak()

#canvas({
  draw.set-style(legend: (fill: white), barchart: (bar-width: .8, cluster-gap: 0))
  chart.barchart(mode: "clustered",
                 size: (9, auto),
                 label-key: 0,
                 value-key: (..range(1, 4)),
                 tick-step: 100,
                 data.slice(3),
                 labels: ([SELF93 #text(size:7pt)[nofeedback]], [SELF93], [SELF91]),
                 horizontal: true,
                 legend: "inner-north-east",)
})

= Quickening

== Idea

Las optimizaciones vistas hasta ahora dependen de tener un JIT compiler. Esta
es una pieza de código compleja y difícil de mantener:
- Requiere conocimiento especializado.
- Requiere un _backend_ de generación de código para cada arquitectura.
- Tiene que mantenerse actualizada ante cambios del intérprete.

#align(center, text(size: 24pt)[¿Podemos hacer lo mismo en un intérprete?])

#pagebreak()

En los lenguajes de alto nivel hay instrucciones muy dinámicas:
- `a + b` puede significar _concatenar strings_ ó _sumar números_.
- `a.b` puede ser acceder a una propiedad o ejecutar un _getter_.
- `a[b]` puede ser un acceso a un array o a un diccionario.
- `a.b()` puede invocar distintos métodos dependiendo de `a`.

#pagebreak()

Podemos definir instrucciones _"de bajo nivel"_ que *preferentemente* intenten
procesar un tipo específico de dato:

- `ADD_INT`: Si los parámetros no son enteros salta a `ADD`, sino los suma.
- `ADD_STR`: Si los parámetros no son string salta a `ADD`, sino los concatena.
- `ADD`: La implementación genérica, revisa los tipos de los parámetros y actúa
  de acuerdo a la semántica del lenguaje.

Alternativamente podemos a cada instrucción agregarle como metadata _"última
versión optimizada vista"_.

#pagebreak()

== Ejemplo


```python
def example(a, b, c):
  return a + b * c
```

#table(
  columns: (auto, auto, auto),
  table.header([Sin optimizar], [`example(1, 2, 3)`]),
  [```
  BINARY_OP *
  BINARY_OP +
  RETURN_VALUE
  ```],
  [```
  BINARY_OP_MULTIPLY_INT
  BINARY_OP_ADD_INT
  RETURN_VALUE
  ```],
)

#table(
  columns: (auto, auto, auto),
  table.header([`example("1", "2", 3)`], [`example(1.0, 2.0, 3.0)`]),
  [```
  BINARY_OP *
  BINARY_OP_ADD_UNICODE
  RETURN_VALUE
  ```],
  [```
  BINARY_OP_MULTIPLY_FLOAT
  BINARY_OP_ADD_FLOAT
  RETURN_VALUE
  ```]
)

== Observaciones

*Quickening* es mucho más fácil de implementar que un JIT compiler. Podemos
verla como un mecanismo _genérico_ para describir _hot paths_: Caminos muy
comunes dentro del intérprete que resulta beneficioso tenerlos separados y
optmizados por fuera del código genérico.  

La implementación de _"Inline Caching Meets Quickening"_ hace uso de generación
de código en tiempo de compilación. Esto baja _aún más_ el costo de
mantenimiento (dado que reduce la cantidad de código total).

== Conclusiones

- El rendimiento mejora entre un 10% y un 70%.
  - Tener en cuenta que `python3` era bastante lento...
- Costo implementativo es bajo.
- Si el sistema _eventualmente_ obtiene un JIT pueden reusarse las anotaciones.
  - #link("https://peps.python.org/pep-0744/")[PEP 744 – JIT Compilation]

== +info

- #link("https://github.com/python/cpython/blob/main/Python/bytecodes.c#L1-L7")[`bytecodes.c`]:
  La descripción de los bytecodes de `python3`.
- #link("https://github.com/python/cpython/tree/main/Tools/cases_generator")[`Tools/cases_generator`]:
  Herramientas que transforman esa descripción en los distintos intérpretes y
  mecanismos de optimización entre ellos.
- #link("https://arxiv.org/abs/2109.02958")[Multi-Level Quickening: Ten Years Later]:
  Describe una versión más completa de esta técnica que alcanzó a speedups de
  5.5x.

= `invokedynamic`: ICs à la Carte

== Idea

Las máquinas virtuales multilenguaje como la JVM tienen que permitir la
representación de muchas semánticas de ejecución diferentes.

El runtime se beneficiaría de permitirle a JRuby o Clojure definir sus propios
mecanismos de lookup.

#align(center)[¿Podemos exponer la invocación de métodos y su cacheo como un API?]

#pagebreak()

`invokedynamic` separa la invocación de métodos en dos partes:
1. El mecanismo de `lookup` que consigue el `MethodHandle` a ser invocado.
2. La construcción de un `CallSite` que representa la invocación a realizar.

El `CallSite` puede ser modificado con el paso del tiempo, permitiendo
adaptarse a los cambios de workload.

== Observaciones

- Las instancias de `MethodHandle` pueden tener una pequeña cantidad de lógica.
  - Habilita la construcción de ICs polimórficas.
- El compilador de la JVM puede inlinear los `MethodHandle`s si se mantienen
  constantes.
- El mecanismo permite invalidar los `CallSite`s dinámicamente.
  - Ante un cambio en una clase, una función, un método, etc.

== Conclusiones

- Las ICs pueden exponerse de forma "segura" como parte de una VM.
- La diferencia de rendimiento es gigante cuando se pueden aprovechar.
  - El trabajo de la gente de JRuby es un ejemplo.
- Aún no está explorado del todo su potencial. Los usos más comunes son:
  - Lambdas
  - Concatenación de strings rápida
  - Instrumentación de bytecode
- Al ser código "de plataforma" el JIT puede ser muy agresivo con cuánta
  importancia darle a los hints (`ConstantCallSite`, `MutableCallSite`,
  `VolatileCallSite`).

= Conclusiones

== ¿El corazón de un runtime eficiente?

- Los programas expresan mucho más polimorfismo del que realmente usan.
  - Esta es una de las observaciones principales que usamos al optimizarlos.
- Las ICs son más que una optimización.
  - Permiten que otras partes del runtime analicen el workload actual.
- Las ICs reducen el costo del polimorfismo no usado.
  - Pero no bajan el costo de escribir código altamente polimórfico.

== Bibliografía

- #link("https://doi.org/10.1145/800017.800542")[L. Peter Deutsch and Allan M. Schiffman. 1984. Efficient implementation of the smalltalk-80 system.]
- #link("https://doi.org/10.1007/BFb0057013")[Hölzle, U., Chambers, C., Ungar, D. 1991. Optimizing dynamically-typed object-oriented languages with polymorphic inline caches.]
- #link("https://doi.org/10.1145/74878.74884")[C. Chambers, D. Ungar, and E. Lee. 1989. An efficient implementation of SELF a dynamically-typed object-oriented language based on prototypes.]
- #link("https://exhibits.stanford.edu/stanford-pubs/catalog/wd794zn0241")[Urs Holzle. 1994. Adaptive Optimization for SELF: Reconciling High Performance with Exploratory Programming.]
- #link("https://dl.acm.org/doi/10.5555/1883978.1884008")[Stefan Brunthaler. 2010. Inline caching meets quickening.]
- #link("https://doi.org/10.1145/1711506.1711508")[John R. Rose. 2009. Bytecodes meet combinators: `invokedynamic` on the JVM.]
//- #link("https://mathiasbynens.be/notes/shapes-ics")[Mathias Bynens, Benedikt Meurer. 2018. JavaScript engine fundamentals: Shapes and Inline Caches]

#align(center, text(size: 24pt)[¿Preguntas?])
