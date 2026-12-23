/* A small system with one of each of what lib/graphboard/source/sysml.ex reads. kettle.json is made from it:
 * sysml -convert api-json kettle.sysml | jq -c '[.[] | with_entries(select(.key | IN("@type","@id","declaredName","declaredShortName","name",
 *   "qualifiedName","owner","ownedMember","type","value","body","isVariation","subsets","redefines","references","referent","chainingFeature",
 *   "ownedReferenceSubsetting","referencedFeature","memberElement","owningRelatedElement","referencedConstraint","client","supplier")))]'
 */
package Kitchen {
    private import ScalarValues::*;
    metadata def SetIn { attribute place : String; }
    item def Water { doc /* what is heated */ }
    part def Heater { port power; attribute watts : Integer; }

    abstract part kettle {
        doc /* It boils water. */
        part jug { port spout; }
        variation part heater : Heater {
            variant part coil { attribute redefines watts = 2000; }
            variant part plate { attribute redefines watts = 1500; }
        }
        variation attribute lid : String {
            @SetIn { place = "the shop"; }
            variant attribute open = "open";
            variant attribute shut = "shut";
        }
        part base { port socket; }
        flow filling of Water from jug.spout to heater.power;
        dependency from heater to base;
    }
    dependency boiling from kettle::jug to kettle::heater;

    part sold :> kettle { part redefines heater = heater::coil; attribute redefines lid default = lid::shut; }
    part mine :> sold { attribute redefines lid = lid::open; }

    requirement <'R1'> safe { doc /* It stops when it is dry. */ }
    satisfy safe by kettle.heater;
    verification dryRun { objective { verify safe; } }
    action def Pour;
    action pour : Pour;
}
