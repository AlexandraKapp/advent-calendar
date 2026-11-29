-- Tattoo: bei 5 Minuten nur Text oder Zeichnung, kein Foto mehr
update public.doors set question = replace(replace(question, 'Als Text, Zeichnung oder Foto.', 'Als Text oder Zeichnung.'),
  'As text, a drawing or a photo.', 'As text or a drawing.')
where kind = 'frei';
