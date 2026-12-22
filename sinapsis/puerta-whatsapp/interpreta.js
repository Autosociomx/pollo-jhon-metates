/* Intérprete de cambios. No adivina: si algo es ambiguo, pregunta y no propone nada. */
function interpretaCambios(texto){
  var n = String(texto||"").toLowerCase().normalize("NFD").replace(/[\u0300-\u036f]/g,"").replace(/(\d),(\d{3})\b/g,"$1$2").replace(/\$\s*/g," $");
  var P = [
    ["boneles",/\bhamburguesas?( de)? bonel+es+\b/],["clasica",/\b(hamburguesas? )?clasicas?\b/],["cheese",/\b(hamburguesas? )?(cheese|con queso)\b/],
    ["super-jhon",/\b(la )?super( jhon| john| jon| yon)?\b/],["pollo-con-botas",/\b(pollo )?(con )?botas\b/],
    ["alitas-24",/\balitas?( de)? 24( piezas?| pzas?| pz)?\b|\b24 (piezas? de )?alitas\b/],["alitas-16",/\balitas?( de)? 16( piezas?| pzas?| pz)?\b|\b16 (piezas? de )?alitas\b/],["alitas-8",/\balitas?( de)? 8( piezas?| pzas?| pz)?\b|\b8 (piezas? de )?alitas\b/],
    ["boneless-250",/\bbonel+es+( de)? (250 ?(gramos|grs?|g)?|un cuarto|cuarto)\b/],["boneless-500",/\bbonel+es+( de)? (500 ?(gramos|grs?|g)?|medio kilo|medio)\b/],["boneless-1kg",/\bbonel+es+( de)? (1 ?(kilo|kg|k)|un kilo|kilo|1000 ?(gramos|grs?|g))\b/],
    ["tiritas-12",/\b(jhon )?tiritas?( de)? 12( piezas?| pzas?| pz)?\b|\b12 tiritas\b/],["tiritas-8",/\b(jhon )?tiritas?( de)? 8( piezas?| pzas?| pz)?\b|\b8 tiritas\b/],["tiritas-4",/\b(jhon )?tiritas?( de)? 4( piezas?| pzas?| pz)?\b|\b4 tiritas\b/]
  ];
  var partes = n.split(/[\n;,]+|\s+y\s+(?=[a-z$])/).map(function(s){return s.trim();}).filter(Boolean);
  if(!partes.length) return {pregunta:"Escriba el cambio. Por ejemplo: «clásica a 115»."};
  var cambios = [];
  for(var i=0;i<partes.length;i++){
    var c = partes[i];
    if(/\bpromo/.test(c)){
      if(/\b(quit|apag|borr|elimin|sac|termin|cancel)/.test(c)){ cambios.push({tipo:"promo",valor:{activa:false}}); continue; }
      return {pregunta:"Para poner una promoción se necesita el texto y las fechas de inicio y término. Llénelas en la sección «Promoción» de su panel."};
    }
    var hall = [];
    P.forEach(function(p){ if(p[1].test(c)) hall.push(p); });
    if(hall.length > 1) return {pregunta:"En «"+c+"» hay más de un platillo. Escriba uno por renglón."};
    if(!hall.length){
      if(/alitas/.test(c)) return {pregunta:"¿Cuáles alitas: 8, 16 o 24 piezas?"};
      if(/tiritas/.test(c)) return {pregunta:"¿Cuáles tiritas: 4, 8 o 12 piezas?"};
      if(/bonel/.test(c)) return {pregunta:"¿Cuál boneless: 250 g, 500 g, 1 kg o la hamburguesa Boneles?"};
      return {pregunta:"No reconocí el platillo en «"+c+"». Escríbalo como aparece en el menú."};
    }
    var id = hall[0][0], resto = c.replace(hall[0][1]," ");
    if(/\d[.]\d/.test(resto)) return {pregunta:"Los precios van en pesos enteros, sin centavos."};
    var nums = resto.match(/\d+/g) || [];
    if(!nums.length){
      if(/\bagotad|\bno (hay|disponible|tenemos|tengo)|\bse (nos )?(acab|termin)|\bapag|\bquit/.test(resto)) { cambios.push({tipo:"disponible",item:id,valor:false}); continue; }
      if(/\bya (hay|tenemos|tengo)|\bprend|\benciend|\bactiv|\bvolvi|\bdisponible/.test(resto)) { cambios.push({tipo:"disponible",item:id,valor:true}); continue; }
      return {pregunta:"¿Qué cambio hago en «"+c+"»? Escriba el precio nuevo, «agotado» o «ya hay»."};
    }
    if(nums.length > 1) return {pregunta:"En «"+c+"» hay más de un número. ¿Cuál es el precio final?"};
    if(/\b(mas|menos)\b/.test(resto) || (/\b(sub|baj|aument)/.test(resto) && !/\b(a|en)\s+\$?\d/.test(resto)) || /%|por ciento/.test(resto)) return {pregunta:"Escriba el precio final, no cuánto sube o baja. Por ejemplo: «clásica a 115»."};
    if(/\bno\b|agotad|\bquit|\bapag/.test(resto)) return {pregunta:"No me quedó claro «"+c+"». Escriba solo el precio nuevo o solo «agotado»."};
    cambios.push({tipo:"precio",item:id,valor:parseInt(nums[0],10)});
  }
  return {cambios:cambios};
}
export { interpretaCambios };
