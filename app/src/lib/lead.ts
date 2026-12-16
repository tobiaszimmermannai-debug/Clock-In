// Azubis können Studioleitung sein (Eintrag in location_managers): in der App zählen sie dann als „manager“,
// die Azubi-Stundenberechnung bleibt über trainee_lead erhalten.
import type { SupabaseClient } from "@supabase/supabase-js";
import type { Role } from "./types";

export async function asLead<T extends { role: Role }>(db: SupabaseClient, p: T): Promise<T & { trainee_lead?: boolean }> {
  if (p.role !== "trainee") return p;
  const { data } = await db.rpc("i_am_lead");
  return data === true ? { ...p, role: "manager", trainee_lead: true } : p;
}
