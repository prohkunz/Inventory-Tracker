-- Runs the psql test scripts (multi_store_tests.sql, integrity_tests.sql) where psql
-- can't connect, such as a Supabase TEST project reached only through its SQL editor.
-- TEST PROJECTS ONLY. Call it inside a block that ends with "raise exception", so that
-- everything the tests write is undone. Returns the number of checks that passed; a
-- failed check stops the run with "FAIL: ...".
-- Understands: \set, \gset, :'name', :name, begin/rollback. Other \ commands are ignored.
create or replace function public.run_psql_script(p_script text) returns integer language plpgsql as $run$
declare
  tok text; stmt text := ''; vars jsonb := '{}'; k text; r jsonb; passed int := 0; undo text[]; s text;
  m text[];
begin
  -- a newline ends a \set line; \gset ends a statement the same way ";" does
  for m in select regexp_matches(p_script || E'\n;',
    $re$(--[^\n]*|'(?:[^']|'')*'|\$q\$(?:[^$]|\$[^q])*\$q\$|\$\$(?:[^$]|\$[^$])*\$\$|\\gset|\\[^\n]*|::|:'[a-z0-9_]+'|:[a-z][a-z0-9_]*|;|[^-'$\\:;]+|.)$re$, 'g')
  loop
    tok := m[1];
    if tok like '--%' then continue;
    elsif tok like '\\set %' then
      k := split_part(tok, ' ', 2);
      vars := vars || jsonb_build_object(k, trim(both '''' from trim(substr(tok, length('\set ' || k) + 1))));
    elsif tok ~ '^:''' then
      k := trim(both '''' from substr(tok, 2));
      if not vars ? k then raise exception 'unknown variable %', k; end if;
      stmt := stmt || quote_literal(vars->>k);
    elsif tok ~ '^:[a-z]' then
      if not vars ? substr(tok, 2) then raise exception 'unknown variable %', tok; end if;
      stmt := stmt || (vars->>substr(tok, 2));
    elsif tok = '\gset' then
      execute 'select to_jsonb(x) from (' || stmt || ') x' into strict r;
      vars := vars || r; stmt := '';
    elsif tok = ';' then
      s := btrim(stmt, E' \n\t\r'); stmt := '';
      if s = '' then continue;
      elsif s = 'begin' then undo := '{}';
      elsif s = 'rollback' then
        begin
          foreach s in array undo loop execute s; end loop;
          raise exception 'undo';
        exception when others then if sqlerrm <> 'undo' then raise; end if;
        end;
        undo := null; s := '';
      elsif undo is not null then undo := undo || s;
      else execute s;
      end if;
      if s ~ 't_assert\(' and s !~* '^(create|grant)' then passed := passed + 1; end if;
    else stmt := stmt || tok;
    end if;
  end loop;
  return passed;
end $run$;
