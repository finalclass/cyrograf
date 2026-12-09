(* OCaml generator: plain algebraic types and Drut conversion, no ppx, no Well.

   The generated library ships its own private [Drut_runtime]; message modules
   expose exactly the text conversions [to_drut]/[from_drut]. Internal
   value-level helpers are shared across modules of the generated library and
   are not a public Drut/Codec surface. *)

module Schema = Cyrograf.Schema
module Naming = Naming

let rec ocaml_type ~profile ~local (type_ : Schema.type_) =
  match type_ with
  | Schema.Primitive Schema.String -> "string"
  | Schema.Primitive Schema.Int ->
    (match profile with Kernel.Native -> "int" | Kernel.Js -> "int64")
  | Schema.Primitive Schema.Float -> "float"
  | Schema.Primitive Schema.Bool -> "bool"
  | Schema.Primitive Schema.Void -> "unit"
  | Schema.Primitive Schema.Date -> "string"
  | Schema.Primitive Schema.Record -> "Drut_runtime.value"
  | Schema.Reference qualified -> reference_path ~local qualified ^ ".t"
  | Schema.List inner -> "(" ^ ocaml_type ~profile ~local inner ^ ") list"
  | Schema.Optional inner -> "(" ^ ocaml_type ~profile ~local inner ^ ") option"

and reference_path ~local (qualified : Schema.qualified) =
  if qualified.module_name = local then qualified.message_name
  else
    Naming.ocaml_module_ref qualified.module_name ^ "." ^ qualified.message_name

let paren expr = "(" ^ expr ^ ")"

let external_enc_name (qualified : Schema.qualified) =
  "__drut_enc_" ^ Naming.snake_case qualified.module_name ^ "__" ^ qualified.message_name

let external_dec_name (qualified : Schema.qualified) =
  "__drut_dec_" ^ Naming.snake_case qualified.module_name ^ "__" ^ qualified.message_name

let rec encode_expr ~all_external ~local buf expr (type_ : Schema.type_) =
  match type_ with
  | Schema.Primitive Schema.String ->
    Printf.sprintf "Drut_runtime.buf_string %s %s" buf expr
  | Schema.Primitive Schema.Int ->
    Printf.sprintf "Drut_runtime.buf_int %s %s" buf expr
  | Schema.Primitive Schema.Float ->
    Printf.sprintf "Drut_runtime.buf_float %s %s" buf expr
  | Schema.Primitive Schema.Bool ->
    Printf.sprintf "Drut_runtime.buf_bool %s %s" buf expr
  | Schema.Primitive Schema.Void ->
    Printf.sprintf "(let _ = %s in Drut_runtime.buf_void %s ())" expr buf
  | Schema.Primitive Schema.Date ->
    Printf.sprintf "Drut_runtime.buf_string %s %s" buf expr
  | Schema.Primitive Schema.Record ->
    Printf.sprintf "Drut_runtime.buf_record %s %s" buf expr
  | Schema.Reference qualified ->
    if (not all_external) && qualified.module_name = local then
      Printf.sprintf "%s.encode_value %s %s" qualified.message_name buf (paren expr)
    else
      Printf.sprintf "%s %s %s" (external_enc_name qualified) buf (paren expr)
  | Schema.List inner ->
    Printf.sprintf "Drut_runtime.buf_list (fun b x -> %s) %s %s"
      (encode_expr ~all_external ~local "b" "x" inner) buf (paren expr)
  | Schema.Optional inner ->
    Printf.sprintf "Drut_runtime.buf_option (fun b x -> %s) %s %s"
      (encode_expr ~all_external ~local "b" "x" inner) buf (paren expr)

let rec decode_expr ~all_external ~local expr (type_ : Schema.type_) =
  match type_ with
  | Schema.Primitive Schema.String ->
    Printf.sprintf "Drut_runtime.dec_string %s" expr
  | Schema.Primitive Schema.Int ->
    Printf.sprintf "Drut_runtime.dec_int %s" expr
  | Schema.Primitive Schema.Float ->
    Printf.sprintf "Drut_runtime.dec_float %s" expr
  | Schema.Primitive Schema.Bool ->
    Printf.sprintf "Drut_runtime.dec_bool %s" expr
  | Schema.Primitive Schema.Void ->
    Printf.sprintf "Drut_runtime.dec_void %s" expr
  | Schema.Primitive Schema.Date ->
    Printf.sprintf "Drut_runtime.dec_string %s" expr
  | Schema.Primitive Schema.Record ->
    Printf.sprintf "Drut_runtime.dec_record %s" expr
  | Schema.Reference qualified ->
    if (not all_external) && qualified.module_name = local then
      Printf.sprintf "%s.decode_value %s" qualified.message_name (paren expr)
    else
      Printf.sprintf "%s %s" (external_dec_name qualified) (paren expr)
  | Schema.List inner ->
    Printf.sprintf "Drut_runtime.dec_list (fun x -> %s) %s"
      (decode_expr ~all_external ~local "x" inner) (paren expr)
  | Schema.Optional inner ->
    Printf.sprintf "Drut_runtime.dec_option (fun x -> %s) %s"
      (decode_expr ~all_external ~local "x" inner) (paren expr)

let external_dependencies ~schema (module_ : Schema.module_) =
  let visited = Hashtbl.create 16 in
  let ordered = ref [] in
  let rec visit_type (type_ : Schema.type_) =
    match type_ with
    | Schema.Primitive _ -> ()
    | Schema.Reference qualified ->
      if qualified.module_name <> module_.name then visit_qualified qualified
    | Schema.List inner | Schema.Optional inner -> visit_type inner
  and visit_qualified (qualified : Schema.qualified) =
    let key = (qualified.module_name, qualified.message_name) in
    if not (Hashtbl.mem visited key) then begin
      Hashtbl.replace visited key ();
      match Schema.find_message schema qualified with
      | None -> ()
      | Some message ->
        (match message.kind with
         | Schema.Struct fields ->
           List.iter (fun (field : Schema.field) -> visit_type field.type_) fields
         | Schema.Variant constructors ->
           List.iter
             (fun (constructor : Schema.constructor) ->
               visit_type constructor.payload)
             constructors);
        ordered := (qualified, message) :: !ordered
    end
  in
  List.iter
    (fun (message : Schema.message) ->
      match message.kind with
      | Schema.Struct fields ->
        List.iter (fun (field : Schema.field) -> visit_type field.type_) fields
      | Schema.Variant constructors ->
        List.iter
          (fun (constructor : Schema.constructor) ->
            visit_type constructor.payload)
          constructors)
    module_.messages;
  List.rev !ordered

let external_codec (qualified : Schema.qualified) (message : Schema.message) =
  let buffer = Buffer.create 512 in
  let p fmt = Printf.bprintf buffer fmt in
  let qual_mod =
    Naming.ocaml_module_ref qualified.module_name ^ "." ^ qualified.message_name
  in
  let enc_name = external_enc_name qualified in
  let dec_name = external_dec_name qualified in
  let local = qualified.module_name in
  (match message.kind with
   | Schema.Struct [] ->
     p "let %s (buf : Buffer.t) (() : %s.t) : (unit, Cyrograf.Error.t) result =\n"
       enc_name qual_mod;
     p "  Buffer.add_string buf \"[]\";\n";
     p "  Ok ()\n\n";
     p "let %s (wire : Drut_runtime.value) : (%s.t, Cyrograf.Error.t) result =\n"
       dec_name qual_mod;
     p "  let open! Drut_runtime.Syntax in\n";
     p "  let* _ = Drut_runtime.dec_struct 0 wire in\n";
     p "  Ok ()\n"
   | Schema.Struct fields ->
     p "let %s (buf : Buffer.t) (v : %s.t) : (unit, Cyrograf.Error.t) result =\n"
       enc_name qual_mod;
     p "  let open! Drut_runtime.Syntax in\n";
     p "  Buffer.add_char buf '[';\n";
     List.iteri
       (fun index (field : Schema.field) ->
         if index > 0 then p "  Buffer.add_char buf ',';\n";
         p "  let* () = Drut_runtime.field %S (%s) in\n" field.name
           (encode_expr ~all_external:true ~local "buf"
              ("v." ^ qual_mod ^ "." ^ Naming.ocaml_field field.name)
              field.type_))
       fields;
     p "  Buffer.add_char buf ']';\n";
     p "  Ok ()\n\n";
     p "let %s (wire : Drut_runtime.value) : (%s.t, Cyrograf.Error.t) result =\n"
       dec_name qual_mod;
     p "  let open! Drut_runtime.Syntax in\n";
     p "  let* arr = Drut_runtime.dec_struct %d wire in\n" (List.length fields);
     List.iteri
       (fun index (field : Schema.field) ->
         p "  let* %s = Drut_runtime.field %S (%s) in\n"
           (Naming.ocaml_field field.name) field.name
           (decode_expr ~all_external:true ~local (Printf.sprintf "arr.(%d)" index)
              field.type_))
       fields;
     p "  Ok {";
     List.iter
       (fun (field : Schema.field) ->
         let fname = Naming.ocaml_field field.name in
         p " %s.%s = %s;" qual_mod fname fname)
       fields;
     p " }\n"
   | Schema.Variant constructors ->
     p "let %s (buf : Buffer.t) (v : %s.t) : (unit, Cyrograf.Error.t) result =\n"
       enc_name qual_mod;
     p "  let open! Drut_runtime.Syntax in\n";
     p "  match v with\n";
     List.iter
       (fun (constructor : Schema.constructor) ->
         match constructor.payload with
         | Schema.Primitive Schema.Void ->
           p "  | %s.%s -> Buffer.add_string buf %S; Ok ()\n"
             qual_mod constructor.name (Printf.sprintf "[%S,null]" constructor.name)
         | type_ ->
           p "  | %s.%s payload ->\n" qual_mod constructor.name;
           p "    Buffer.add_string buf %S;\n" (Printf.sprintf "[%S," constructor.name);
           p "    let* () = %s in\n"
             (encode_expr ~all_external:true ~local "buf" "payload" type_);
           p "    Buffer.add_char buf ']';\n";
           p "    Ok ()\n")
       constructors;
     p "\n";
     p "let %s (wire : Drut_runtime.value) : (%s.t, Cyrograf.Error.t) result =\n"
       dec_name qual_mod;
     p "  let open! Drut_runtime.Syntax in\n";
     p "  match wire with\n";
     List.iter
       (fun (constructor : Schema.constructor) ->
         match constructor.payload with
         | Schema.Primitive Schema.Void ->
           p "  | `List [ `String %S; `Null ] -> Ok %s.%s\n"
             constructor.name qual_mod constructor.name
         | type_ ->
           p "  | `List [ `String %S; payload ] ->\n" constructor.name;
           p "    let* p = %s in\n"
             (decode_expr ~all_external:true ~local "payload" type_);
           p "    Ok (%s.%s p)\n" qual_mod constructor.name)
       constructors;
     p "  | _ ->\n";
     p "    Drut_runtime.error ~code:Cyrograf.Error.Code.invalid_variant\n";
     p "      %S\n" (message.name ^ ": unexpected Drut variant"));
  Buffer.contents buffer

let text_conversions buffer =
  let p fmt = Printf.bprintf buffer fmt in
  let prefix = "" in
  p "\n";
  p "  let to_drut (v : t) : (string, Cyrograf.Error.t) result =\n";
  p "    let buf = Buffer.create 256 in\n";
  p "    match %s buf v with\n" (prefix ^ "encode_value");
  p "    | Ok () -> Ok (Buffer.contents buf)\n";
  p "    | Error _ as error -> error\n\n";
  p "  let from_drut (text : string) : (t, Cyrograf.Error.t) result =\n";
  p "    match Drut_runtime.of_string text with\n";
  p "    | Ok wire -> %s wire\n" (prefix ^ "decode_value");
  p "    | Error _ as error -> error\n"

let struct_module ~profile ~module_name (message : Schema.message) fields =
  let buffer = Buffer.create 512 in
  let p fmt = Printf.bprintf buffer fmt in
  let local = module_name in
  p "module %s = struct\n" message.name;
  (match fields with
   | [] ->
     p "  type t = unit\n\n";
     p "  let make () = ()\n\n";
     p "  let encode_value (buf : Buffer.t) () : (unit, Cyrograf.Error.t) result =\n";
     p "    Buffer.add_string buf \"[]\";\n";
     p "    Ok ()\n\n";
     p "  let decode_value (wire : Drut_runtime.value) : (t, Cyrograf.Error.t) result =\n";
     p "    let open! Drut_runtime.Syntax in\n";
     p "    let* _ = Drut_runtime.dec_struct 0 wire in\n";
     p "    Ok ()\n"
   | fields ->
     p "  type t = {\n";
     List.iter
       (fun (field : Schema.field) ->
p "    %s : %s;\n" (Naming.ocaml_field field.name)
           (ocaml_type ~profile ~local field.type_))
       fields;
      p "  }\n\n";
      p "  let make";
     List.iter
       (fun (field : Schema.field) ->
         match field.type_ with
         | Schema.Optional _ -> p " ?%s" (Naming.ocaml_field field.name)
         | _ -> p " ~%s" (Naming.ocaml_field field.name))
       fields;
     p " () =\n    {";
     List.iter
       (fun (field : Schema.field) ->
         p " %s = %s;" (Naming.ocaml_field field.name)
           (Naming.ocaml_field field.name))
       fields;
     p " }\n\n";
     p "  let encode_value (buf : Buffer.t) (v : t) : (unit, Cyrograf.Error.t) result =\n";
     p "    let open! Drut_runtime.Syntax in\n";
     p "    Buffer.add_char buf '[';\n";
     List.iteri
       (fun index (field : Schema.field) ->
         if index > 0 then p "    Buffer.add_char buf ',';\n";
         p "    let* () = Drut_runtime.field %S (%s) in\n" field.name
           (encode_expr ~all_external:false ~local "buf"
              ("v." ^ Naming.ocaml_field field.name)
              field.type_))
       fields;
     p "    Buffer.add_char buf ']';\n";
     p "    Ok ()\n\n";
     p "  let decode_value (wire : Drut_runtime.value) : (t, Cyrograf.Error.t) result =\n";
     p "    let open! Drut_runtime.Syntax in\n";
     p "    let* arr = Drut_runtime.dec_struct %d wire in\n" (List.length fields);
     List.iteri
       (fun index (field : Schema.field) ->
         p "    let* %s = Drut_runtime.field %S (%s) in\n"
           (Naming.ocaml_field field.name) field.name
           (decode_expr ~all_external:false ~local (Printf.sprintf "arr.(%d)" index) field.type_))
       fields;
     p "    Ok {";
     List.iter
       (fun (field : Schema.field) ->
         p " %s = %s;" (Naming.ocaml_field field.name)
           (Naming.ocaml_field field.name))
       fields;
     p " }\n");
  text_conversions buffer;
  p "end\n";
  Buffer.contents buffer

let variant_module ~profile ~module_name (message : Schema.message) constructors =
  let buffer = Buffer.create 512 in
  let p fmt = Printf.bprintf buffer fmt in
  let local = module_name in
  let payload_type (constructor : Schema.constructor) =
    match constructor.payload with
    | Schema.Primitive Schema.Void -> None
    | type_ -> Some (ocaml_type ~profile ~local type_)
  in
  p "module %s = struct\n" message.name;
  p "  type t =\n";
  List.iter
    (fun (constructor : Schema.constructor) ->
      match payload_type constructor with
      | None -> p "    | %s\n" constructor.name
      | Some type_ -> p "    | %s of %s\n" constructor.name type_)
    constructors;
  p "\n";
  p "  let encode_value (buf : Buffer.t) (v : t) : (unit, Cyrograf.Error.t) result =\n";
  p "    let open! Drut_runtime.Syntax in\n";
  p "    match v with\n";
  List.iter
    (fun (constructor : Schema.constructor) ->
      match constructor.payload with
      | Schema.Primitive Schema.Void ->
        p "    | %s -> Buffer.add_string buf %S; Ok ()\n" constructor.name
          (Printf.sprintf "[%S,null]" constructor.name)
      | type_ ->
        p "    | %s payload ->\n" constructor.name;
        p "      Buffer.add_string buf %S;\n" (Printf.sprintf "[%S," constructor.name);
        p "      let* () = %s in\n"
          (encode_expr ~all_external:false ~local "buf" "payload" type_);
        p "      Buffer.add_char buf ']';\n";
        p "      Ok ()\n")
    constructors;
  p "\n";
  p "  let decode_value (wire : Drut_runtime.value) : (t, Cyrograf.Error.t) result =\n";
  p "    let open! Drut_runtime.Syntax in\n";
  p "    match wire with\n";
  List.iter
    (fun (constructor : Schema.constructor) ->
      match constructor.payload with
      | Schema.Primitive Schema.Void ->
        p "    | `List [ `String %S; `Null ] -> Ok %s\n" constructor.name
          constructor.name
      | type_ ->
        p "    | `List [ `String %S; payload ] ->\n" constructor.name;
        p "      let* p = %s in\n"
          (decode_expr ~all_external:false ~local "payload" type_);
        p "      Ok (%s p)\n" constructor.name)
    constructors;
  p "    | _ ->\n";
  p "      Drut_runtime.error ~code:Cyrograf.Error.Code.invalid_variant\n";
  p "        %S\n" (message.name ^ ": unexpected Drut variant");
  p "\n";
  text_conversions buffer;
  p "end\n";
  Buffer.contents buffer

let message_module ~profile ~module_name (message : Schema.message) =
  match message.kind with
  | Schema.Struct fields -> struct_module ~profile ~module_name message fields
  | Schema.Variant constructors -> variant_module ~profile ~module_name message constructors

let struct_signature ~profile ~module_name (message : Schema.message) fields =
  let buffer = Buffer.create 256 in
  let p fmt = Printf.bprintf buffer fmt in
  let local = module_name in
  p "module %s : sig\n" message.name;
  (match fields with
   | [] -> p "  type t = unit\n"
   | fields ->
     p "  type t = {\n";
     List.iter
       (fun (field : Schema.field) ->
p "    %s : %s;\n" (Naming.ocaml_field field.name)
           (ocaml_type ~profile ~local field.type_))
       fields;
      p "  }\n");
  p "\n  val make :";
  List.iter
    (fun (field : Schema.field) ->
      match field.type_ with
      | Schema.Optional inner ->
        p " ?%s:%s ->" (Naming.ocaml_field field.name) (ocaml_type ~profile ~local inner)
      | _ ->
        p " %s:%s ->" (Naming.ocaml_field field.name)
          (ocaml_type ~profile ~local field.type_))
    fields;
  p " unit -> t\n";
  p "  val to_drut : t -> (string, Cyrograf.Error.t) result\n";
  p "  val from_drut : string -> (t, Cyrograf.Error.t) result\n";
  p "end\n";
  Buffer.contents buffer

let variant_signature ~profile ~module_name (message : Schema.message) constructors =
  let buffer = Buffer.create 256 in
  let p fmt = Printf.bprintf buffer fmt in
  let local = module_name in
  p "module %s : sig\n" message.name;
  p "  type t =\n";
  List.iter
    (fun (constructor : Schema.constructor) ->
      match constructor.payload with
      | Schema.Primitive Schema.Void -> p "    | %s\n" constructor.name
      | type_ -> p "    | %s of %s\n" constructor.name (ocaml_type ~profile ~local type_))
    constructors;
  p "  val to_drut : t -> (string, Cyrograf.Error.t) result\n";
  p "  val from_drut : string -> (t, Cyrograf.Error.t) result\n";
  p "end\n";
  Buffer.contents buffer

let message_signature ~profile ~module_name (message : Schema.message) =
  match message.kind with
  | Schema.Struct fields -> struct_signature ~profile ~module_name message fields
  | Schema.Variant constructors -> variant_signature ~profile ~module_name message constructors

let generate_module ~schema ~profile (module_ : Schema.module_) =
  let buffer = Buffer.create 2048 in
  let p fmt = Printf.bprintf buffer fmt in
  p "(* Generated by Cyrograf. Do not edit. *)\n";
  p "[@@@warning \"-32\"]\n\n";
  external_dependencies ~schema module_
  |> List.iter (fun (qualified, message) ->
      p "%s\n" (external_codec qualified message));
  Naming.topo_sort module_
  |> List.iter (fun message -> p "%s\n" (message_module ~profile ~module_name:module_.name message));
  Buffer.contents buffer

let generate_signature ~profile (module_ : Schema.module_) =
  let buffer = Buffer.create 2048 in
  Buffer.add_string buffer "(* Generated by Cyrograf. Do not edit. *)\n\n";
  let p fmt = Printf.bprintf buffer fmt in
  Naming.topo_sort module_
  |> List.iter (fun message ->
      p "%s\n" (message_signature ~profile ~module_name:module_.name message));
  Buffer.contents buffer

let dune_file ~library =
  Printf.sprintf "(library\n\
  \ (name %s)\n\
  \ (libraries cyrograf yojson))\n" library

let runtime_artifact ~profile =
  { Kernel.path = "ocaml/drut_runtime.ml"; contents = Ocaml_runtime.source ~profile }