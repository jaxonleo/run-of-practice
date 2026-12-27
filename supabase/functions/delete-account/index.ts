// Permanently deletes the signed-in coach's account (Settings > Account).
// Body: { choices: { [teamId]: anotherCoachUserId | 'delete' } }, one entry
// for each team shared with other coaches.
//
// Order matters: the choices are checked before anything changes, then any
// subscription is cancelled so a deleted account is never billed again, then
// delete_account() removes everything in one transaction. If that last step
// fails the coach still has their account and can try again.
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2'
import { stripe, json, corsHeaders } from '../_shared/stripe.ts'

const ENDED = ['canceled', 'incomplete_expired']

async function cancelSubscriptions(customer: string) {
  const subs = await stripe('GET', '/subscriptions', { customer, status: 'all', limit: 100 })
  for (const sub of subs.data || []) {
    if (!ENDED.includes(sub.status)) await stripe('DELETE', `/subscriptions/${sub.id}`)
  }
}

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: corsHeaders })
  if (req.method !== 'POST') return json({ error: 'Not found.' }, 404)
  try {
    const userClient = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_ANON_KEY')!, {
      global: { headers: { Authorization: req.headers.get('Authorization') || '' } },
    })
    const { data: { user } } = await userClient.auth.getUser()
    if (!user) return json({ error: 'Sign in first.' }, 401)

    const body = await req.json().catch(() => ({}))
    const choices = body && typeof body.choices === 'object' && body.choices && !Array.isArray(body.choices) ? body.choices : {}
    const admin = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!)

    const { error: choiceError } = await admin.rpc('check_account_deletion', { p_user_id: user.id, p_choices: choices })
    if (choiceError) {
      if (/^team_choice/.test(choiceError.message)) {
        return json({ error: 'Your teams changed. Check what happens to each one and try again.', code: 'team_choice' }, 409)
      }
      throw choiceError
    }

    const { data: plan, error: planError } = await admin.from('entitlement_plan_state')
      .select('stripe_customer_id').eq('subject_type', 'user').eq('user_id', user.id).maybeSingle()
    if (planError) throw planError
    if (plan && plan.stripe_customer_id) await cancelSubscriptions(plan.stripe_customer_id)

    const { error } = await admin.rpc('delete_account', { p_user_id: user.id, p_choices: choices })
    if (error) throw error
    return json({ ok: true })
  } catch (e) {
    console.error('delete-account failed', e)
    return json({ error: 'Your account could not be deleted. Try again.' }, 500)
  }
})
