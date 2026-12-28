#include "RiveMetadataBridge.h"
#include "rive/artboard.hpp"
#include "rive/animation/animation_state.hpp"
#include "rive/animation/layer_state.hpp"
#include "rive/animation/linear_animation.hpp"
#include "rive/animation/state_machine.hpp"
#include "rive/animation/state_machine_layer.hpp"
#include "rive/animation/state_transition.hpp"
#include "rive/animation/transition_viewmodel_condition.hpp"
#include "rive/animation/transition_value_number_comparator.hpp"
#include "rive/animation/transition_value_trigger_comparator.hpp"
#include "rive/core/binary_reader.hpp"
#include "rive/data_bind/bindable_property_number.hpp"
#include "rive/data_bind/bindable_property_trigger.hpp"
#include "rive/data_bind/data_bind_context.hpp"
#include "rive/importers/runtime_object_reader.hpp"
#include "rive/runtime_header.hpp"
#include "rive/viewmodel/viewmodel.hpp"
#include "rive/viewmodel/viewmodel_property.hpp"
#include <algorithm>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <iomanip>
#include <limits>
#include <memory>
#include <optional>
#include <vector>
#include <set>
#include <sstream>
#include <stdexcept>
#include <string>

namespace
{
using namespace rive;

const char* viewModelPropertyName(uint16_t type)
{
    switch (type)
    {
#include "ViewModelPropertyNames.inc"
        default: return "unknown";
    }
}

// Metadata keeps authored presence and full-width binding IDs. The
// official runtime intentionally stores IDs in uint32_t; its path decoder
// does not propagate an inner varint's error. A corrupted path may otherwise
// turn into [0,0] and incorrectly name a real root property.
struct ObservedProperties
{
    explicit ObservedProperties(int type) : objectType(type) {}
    int objectType;
    std::vector<uint16_t> seen;
    std::optional<std::vector<uint64_t>> path;
    bool hasConverter = false;
    const char* error = nullptr;

    static bool observe(void* context,uint16_t key,const uint8_t* bytes,size_t count)
    {
        auto& self=*static_cast<ObservedProperties*>(context);
        try { return self.observeProperty(key,bytes,count); }
        catch (...) { self.error="Unable to observe Rive property"; return false; }
    }

    bool observeProperty(uint16_t key,const uint8_t* bytes,size_t count)
    {
        auto& self=*this;
        if(std::find(self.seen.begin(),self.seen.end(),key)!=self.seen.end())
        {
            self.error="Repeated property in Rive object";
            return false;
        }
        self.seen.push_back(key);
        if(self.objectType!=DataBindContext::typeKey)return true;
        if(key==DataBindBase::converterIdPropertyKey)self.hasConverter=true;
        if(key!=DataBindContextBase::sourcePathIdsPropertyKey)return true;
        BinaryReader outer(Span<const uint8_t>(bytes,count));
        auto data=outer.readBytes();
        if(outer.hasError() || !outer.reachedEnd())
        {
            self.error="Malformed binding path";
            return false;
        }
        BinaryReader reader(data);
        self.path.emplace();
        while(!reader.reachedEnd())
        {
            auto value=reader.readVarUint64();
            if(reader.hasError() || value>uint64_t(std::numeric_limits<int64_t>::max()))
            {
                self.error="Invalid binding path integer";
                return false;
            }
            self.path->push_back(value);
        }
        return true;
    }
};

// Internal JSON transport, not the public catalog or a binary decoder.
class Rows
{
    std::ostringstream m_out;
    bool m_first = true;

    void quoted(const std::string& str)
    {
        m_out << '"';
        for (unsigned char ch : str)
        {
            switch (ch)
            {
                case '"': m_out << "\\\""; break;
                case '\\': m_out << "\\\\"; break;
                case '\n': m_out << "\\n"; break;
                case '\r': m_out << "\\r"; break;
                case '\t': m_out << "\\t"; break;
                default:
                    if (ch < 32)
                    {
                        constexpr char hex[] = "0123456789abcdef";
                        m_out << "\\u00" << hex[ch >> 4] << hex[ch & 15];
                    }
                    else m_out << static_cast<char>(ch);
                    break;
            }
        }
        m_out << '"';
    }

    void field(const char* key)
    {
        m_out << ',';
        quoted(key);
        m_out << ':';
    }

    void begin(const char* kind)
    {
        if (!m_first) m_out << ',';
        m_first = false;
        m_out << "{\"kind\":";
        quoted(kind);
    }

    void text(const char* key, const std::string& value)
    {
        field(key);
        quoted(value);
    }

    void integer(const char* key, int64_t value)
    {
        field(key);
        m_out << value;
    }

    void number(const char* key, double value)
    {
        if (!std::isfinite(value))
            throw std::runtime_error(std::string("Invalid numeric field ") + key);
        field(key);
        m_out << value;
    }

    void nameRow(const char* kind, const std::string& name)
    {
        begin(kind);
        text("name",name);
    }

    void end() { m_out << '}'; }

public:
    explicit Rows(const RuntimeHeader& header)
    {
        // Locale-independent decimal spelling and exact float32-to-double
        // round trip through Swift's JSON decoder.
        m_out.imbue(std::locale::classic());
        m_out << std::setprecision(std::numeric_limits<double>::max_digits10)
              << "{\"major\":" << header.majorVersion() << ",\"minor\":"
              << header.minorVersion() << ",\"rows\":[";
    }

    void add(Core& object,const ObservedProperties& observed)
    {
        const auto type = object.coreType();
        if (type == Artboard::typeKey)
        {
            auto* board = object.as<Artboard>();
            nameRow("artboard",board->name());
            number("width",board->width());
            number("height",board->height());
            if (board->viewModelId() != kEmptyId)
                integer("viewModel",board->viewModelId());
        }
        else if (type == LinearAnimation::typeKey)
        {
            auto* timeline = object.as<LinearAnimation>();
            nameRow("timeline",timeline->name());
            integer("frames",timeline->duration());
            integer("fps",timeline->fps());
            number("speed",timeline->speed());
            integer("loop",timeline->loopValue());
            if (timeline->enableWorkArea())
            {
                integer("workStart",timeline->workStart()==uint32_t(-1)?0:timeline->workStart());
                integer("workEnd",timeline->workEnd()==uint32_t(-1)?timeline->duration():timeline->workEnd());
            }
        }
        else if (type == StateMachine::typeKey)
            nameRow("machine",object.as<StateMachine>()->name());
        else if (type == StateMachineLayer::typeKey)
            nameRow("layer",object.as<StateMachineLayer>()->name());
        else if (type == AnimationState::typeKey)
        {
            begin("animationState");
            auto id=object.as<AnimationState>()->animationId();
            integer("timeline",id==kEmptyId?int64_t(-1):int64_t(id));
        }
        else if (object.is<LayerState>())
            begin("layerState");
        else if (object.is<StateTransition>())
        {
            begin("transition");
            auto id=object.as<StateTransition>()->stateToId();
            integer("destination",id==kEmptyId?int64_t(-1):int64_t(id));
        }
        else if (type == ViewModel::typeKey)
            nameRow("viewModel",object.as<ViewModel>()->name());
        else if (object.is<ViewModelProperty>())
        {
            nameRow("viewModelProperty",object.as<ViewModelProperty>()->name());
            text("propertyType",viewModelPropertyName(type));
        }
        else if (type == TransitionViewModelCondition::typeKey)
        {
            begin("condition");
            integer("operation",object.as<TransitionViewModelCondition>()->opValue());
        }
        else if (type == BindablePropertyNumber::typeKey)
            begin("numberBinding");
        else if (type == BindablePropertyTrigger::typeKey)
            begin("triggerBinding");
        else if (type == DataBindContext::typeKey)
        {
            auto* bind=object.as<DataBindContext>();
            begin("dataBind");
            integer("propertyKey",bind->propertyKey());
            integer("flags",bind->flags());
            field("hasConverter");
            m_out << (observed.hasConverter?"true":"false");
            if (observed.path)
            {
                field("path");
                m_out << '[';
                for(size_t i=0;i<observed.path->size();++i)
                {
                    if(i)m_out << ',';
                    m_out << (*observed.path)[i];
                }
                m_out << ']';
            }
        }
        else if (type == TransitionValueNumberComparator::typeKey)
        {
            begin("numberValue");
            number("value",object.as<TransitionValueNumberComparator>()->value());
        }
        else if (type == TransitionValueTriggerComparator::typeKey)
            begin("triggerValue");
        else return;
        end();
    }

    std::string finish(const std::set<int>& unknown)
    {
        m_out << "],\"unknown\":[";
        bool first=true;
        for(int type:unknown)
        {
            if(!first)m_out<<',';
            first=false;
            m_out<<type;
        }
        m_out << "]}";
        return m_out.str();
    }
};

std::string readMetadata(const uint8_t* bytes,size_t count)
{
    if (!bytes || !count) throw std::runtime_error("Not a Rive stream");
    BinaryReader reader(Span<const uint8_t>(bytes,count));
    RuntimeHeader header;
    if (!RuntimeHeader::read(reader,header,true) || reader.hasError())
        throw std::runtime_error("Invalid Rive header");
    if (header.majorVersion()!=7)
        throw std::runtime_error("Unsupported Rive format "+std::to_string(header.majorVersion())+"."+
                                 std::to_string(header.minorVersion())+"; expected major 7");

    Rows rows(header);
    std::set<int> unknown;
    while (!reader.reachedEnd())
    {
        BinaryReader peek=reader;
        const int type=peek.readVarUintAs<int>();
        if (peek.hasError()) throw std::runtime_error("Invalid object type");
        if (type==0)
        {
            // Retain the previous catalog's permitted zero alignment tail.
            if (!std::all_of(reader.position(),reader.endPosition(),[](uint8_t b){return b==0;}))
                throw std::runtime_error("Unexpected zero object type");
            break;
        }
        bool malformed=false;
        ObservedProperties observed(type);
        std::unique_ptr<Core> object(readRuntimeObject(reader,header,malformed,&ObservedProperties::observe,&observed));
        if(observed.error)throw std::runtime_error(observed.error);
        if (malformed || reader.hasError())
            throw std::runtime_error("Malformed Rive object at byte "+
                                     std::to_string(reader.position()-bytes));
        if (object) rows.add(*object,observed);
        else unknown.insert(type);
    }
    return rows.finish(unknown);
}

char* copyBuffer(const char* bytes,size_t count)
{
    if(count==std::numeric_limits<size_t>::max())return nullptr;
    char* buffer=static_cast<char*>(std::malloc(count+1));
    if(buffer)
    {
        std::memcpy(buffer,bytes,count);
        buffer[count]='\0';
    }
    return buffer;
}
} // namespace

RiveMetadataResult rive_metadata_read(const uint8_t* bytes,size_t count)
{
    try
    {
        auto json=readMetadata(bytes,count);
        auto* buffer=copyBuffer(json.data(),json.size());
        if(!buffer)return {nullptr,0,nullptr};
        return {buffer,json.size(),nullptr};
    }
    catch(const std::exception& error)
    {
        return {nullptr,0,copyBuffer(error.what(),std::strlen(error.what()))};
    }
    catch(...)
    {
        return {nullptr,0,copyBuffer("Failed to read Rive metadata",sizeof("Failed to read Rive metadata")-1)};
    }
}
void rive_metadata_free(char* buffer) { std::free(buffer); }
