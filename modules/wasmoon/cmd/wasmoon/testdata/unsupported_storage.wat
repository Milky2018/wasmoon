(module
  (type $f (func))
  (type $c (cont $f))
  (type $s (struct (field (ref null $c))))
  (func struct.new_default $s drop))
