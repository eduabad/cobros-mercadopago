# Cobros con Mercado Pago (paquete)

Paquete independiente para cobrar con Mercado Pago en una app hecha con **Supabase + Next.js**: pago puntual, débito automático, cuotas por período, devoluciones y avisos firmados. No sabe nada de la app que lo usa: la app decide qué se habilita con cada pago.

- **Cómo incorporarlo a tu app, paso a paso:** [`INCORPORAR.md`](INCORPORAR.md)
- **Qué trae y cómo funciona por dentro:** [`LEEME.md`](LEEME.md)
- **App mínima de ejemplo que ya lo usa:** [`ejemplo/`](ejemplo/)

Cada proyecto usa su propia copia: copiá la carpeta a tu repositorio y seguí `INCORPORAR.md`. Los cambios generales se proponen acá, no en la copia de cada app.

**Probado:** pruebas de la base (179), pruebas del programa (69), control de que se copia solo, y un recorrido con Mercado Pago de prueba (pago, débito con su primera cuota, devolución). **No probado todavía:** avisos de Mercado Pago llegando a una dirección publicada (se simularon con la firma real) y los nombres de los menús del panel de Mercado Pago que cita la guía.
