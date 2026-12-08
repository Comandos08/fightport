-- Public passport views expose explicit, non-sensitive columns without
-- requiring unrestricted SELECT policies on their base tables.
CREATE OR REPLACE VIEW public.schools_public
  WITH (security_invoker = false)
AS
SELECT id, name, martial_art, logo_url, city, state, created_at
FROM public.schools;

CREATE OR REPLACE VIEW public.practitioners_public
  WITH (security_invoker = false)
AS
SELECT
  p.id,
  p.fp_id,
  p.first_name,
  p.last_name,
  p.photo_url,
  p.martial_art,
  p.current_belt,
  p.school_id,
  p.created_at,
  p.updated_at,
  s.name AS school_name,
  s.martial_art AS school_martial_art
FROM public.practitioners p
LEFT JOIN public.schools_public s ON s.id = p.school_id;

CREATE OR REPLACE VIEW public.achievements_public
  WITH (security_invoker = false)
AS
SELECT
  id,
  practitioner_id,
  school_id,
  belt,
  degree,
  graduation_date,
  graduated_by,
  notes,
  hash,
  created_at
FROM public.achievements;

GRANT SELECT ON public.schools_public TO anon, authenticated;
GRANT SELECT ON public.practitioners_public TO anon, authenticated;
GRANT SELECT ON public.achievements_public TO anon, authenticated;

DROP POLICY IF EXISTS schools_public_read ON public.schools;
DROP POLICY IF EXISTS practitioners_public_read ON public.practitioners;
DROP POLICY IF EXISTS achievements_public_read ON public.achievements;

REVOKE SELECT ON public.schools FROM PUBLIC, anon;
REVOKE SELECT ON public.practitioners FROM PUBLIC, anon;
REVOKE SELECT ON public.achievements FROM PUBLIC, anon;

-- Preserve school access to its own achievement history.
CREATE POLICY achievements_school_select
ON public.achievements
FOR SELECT
TO authenticated
USING (school_id = auth.uid());

-- Contact submissions are inserted by the server-side contact service.
DROP POLICY IF EXISTS "Anyone can submit contact form" ON public.contact_submissions;
REVOKE INSERT ON public.contact_submissions FROM PUBLIC, anon, authenticated;
GRANT INSERT ON public.contact_submissions TO service_role;

-- Replace caller-shaped dynamic SQL with fixed, allowlisted statements.
CREATE OR REPLACE FUNCTION public.admin_update_practitioner(
  p_practitioner_id uuid,
  p_changes jsonb,
  p_reason text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $function$
DECLARE
  v_current public.practitioners%ROWTYPE;
  k text;
  v_new text;
  v_old text;
  v_allowed text[] := ARRAY['first_name','last_name','cpf','birth_date','gender','father_name','mother_name','photo_url','current_belt','martial_art'];
BEGIN
  IF NOT public.is_admin(auth.uid()) THEN
    RAISE EXCEPTION 'Not authorized';
  END IF;
  IF p_reason IS NULL OR length(trim(p_reason)) = 0 THEN
    RAISE EXCEPTION 'Reason is required';
  END IF;
  IF p_changes IS NULL OR p_changes = '{}'::jsonb THEN
    RAISE EXCEPTION 'No changes provided';
  END IF;

  SELECT * INTO v_current
  FROM public.practitioners
  WHERE id = p_practitioner_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Practitioner not found';
  END IF;

  FOR k IN SELECT jsonb_object_keys(p_changes) LOOP
    IF NOT (k = ANY(v_allowed)) THEN
      RAISE EXCEPTION 'Field % is not editable', k;
    END IF;

    v_new := p_changes ->> k;
    v_old := CASE k
      WHEN 'first_name' THEN v_current.first_name
      WHEN 'last_name' THEN v_current.last_name
      WHEN 'cpf' THEN v_current.cpf
      WHEN 'birth_date' THEN v_current.birth_date::text
      WHEN 'gender' THEN v_current.gender
      WHEN 'father_name' THEN v_current.father_name
      WHEN 'mother_name' THEN v_current.mother_name
      WHEN 'photo_url' THEN v_current.photo_url
      WHEN 'current_belt' THEN v_current.current_belt
      WHEN 'martial_art' THEN v_current.martial_art
    END;

    IF v_old IS DISTINCT FROM v_new THEN
      CASE k
        WHEN 'first_name' THEN
          UPDATE public.practitioners SET first_name = v_new, updated_at = NOW() WHERE id = p_practitioner_id;
        WHEN 'last_name' THEN
          UPDATE public.practitioners SET last_name = v_new, updated_at = NOW() WHERE id = p_practitioner_id;
        WHEN 'cpf' THEN
          UPDATE public.practitioners SET cpf = v_new, updated_at = NOW() WHERE id = p_practitioner_id;
        WHEN 'birth_date' THEN
          UPDATE public.practitioners SET birth_date = NULLIF(v_new, '')::date, updated_at = NOW() WHERE id = p_practitioner_id;
        WHEN 'gender' THEN
          UPDATE public.practitioners SET gender = v_new, updated_at = NOW() WHERE id = p_practitioner_id;
        WHEN 'father_name' THEN
          UPDATE public.practitioners SET father_name = v_new, updated_at = NOW() WHERE id = p_practitioner_id;
        WHEN 'mother_name' THEN
          UPDATE public.practitioners SET mother_name = v_new, updated_at = NOW() WHERE id = p_practitioner_id;
        WHEN 'photo_url' THEN
          UPDATE public.practitioners SET photo_url = v_new, updated_at = NOW() WHERE id = p_practitioner_id;
        WHEN 'current_belt' THEN
          UPDATE public.practitioners SET current_belt = v_new, updated_at = NOW() WHERE id = p_practitioner_id;
        WHEN 'martial_art' THEN
          UPDATE public.practitioners SET martial_art = v_new, updated_at = NOW() WHERE id = p_practitioner_id;
      END CASE;

      INSERT INTO public.admin_audit_log (admin_id, action, target_type, target_id, metadata)
      VALUES (
        auth.uid(),
        'practitioner.update',
        'practitioner',
        p_practitioner_id::text,
        jsonb_build_object('field', k, 'old_value', v_old, 'new_value', v_new, 'reason', p_reason)
      );
    END IF;
  END LOOP;
END;
$function$;

REVOKE EXECUTE ON FUNCTION public.admin_update_practitioner(uuid, jsonb, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_update_practitioner(uuid, jsonb, text) TO authenticated, service_role;