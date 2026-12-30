#include "RiveMetadataBridge.h"
#include "rive/artboard.hpp"
#include "rive/animation/linear_animation.hpp"
#include "rive/animation/state_machine.hpp"
#include "rive/core/binary_reader.hpp"
#include "rive/importers/runtime_object_reader.hpp"
#include "rive/runtime_header.hpp"
#include "rive/viewmodel/viewmodel.hpp"
#include "rive/viewmodel/viewmodel_property.hpp"
#include "rive/viewmodel/viewmodel_instance.hpp"
#include "rive/viewmodel/viewmodel_property_viewmodel.hpp"
#include "rive/viewmodel/viewmodel_property_enum_custom.hpp"
#include "rive/viewmodel/data_enum.hpp"
#include "rive/viewmodel/data_enum_custom.hpp"
#include "rive/viewmodel/data_enum_value.hpp"
#include "rive/view_model_type.hpp"
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <iomanip>
#include <limits>
#include <memory>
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

// Internal JSON transport, not the public catalog or a binary decoder.
class Rows
{
    std::ostringstream m_out;
    bool m_first = true;
    bool m_insideArtboard = false;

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

    void boolean(const char* key, bool value)
    {
        field(key);
        m_out << (value ? "true" : "false");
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

    void add(Core& object)
    {
        const auto type = object.coreType();
        if (type == Artboard::typeKey)
        {
            m_insideArtboard = true;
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
        else if (type == ViewModel::typeKey)
        {
            auto* model = object.as<ViewModel>();
            nameRow("viewModel",model->name());
            boolean("isGlobal",static_cast<ViewModelType>(model->viewModelType()) == ViewModelType::global);
        }
        else if (type == ViewModelInstance::typeKey)
        {
            // Match ViewModelInstance::import: only file-level instances
            // appear in the runtime model's list of named presets, not
            // embedded artboard-local instances.
            if (m_insideArtboard) return;
            auto* instance = object.as<ViewModelInstance>();
            nameRow("viewModelInstance",instance->name());
            integer("viewModel",instance->viewModelId());
        }
        else if (type == DataEnum::typeKey || type == DataEnumCustom::typeKey)
        {
            // Both kinds occupy an entry in File::m_Enums. Keep even unnamed
            // definitions so the following custom enum IDs stay aligned.
            nameRow("dataEnum",object.as<DataEnum>()->enumName());
            boolean("enumIsCustom",type == DataEnumCustom::typeKey);
        }
        else if (type == DataEnumValue::typeKey)
        {
            // SDK enum getters/setters use the key, not the value label.
            nameRow("dataEnumCase",object.as<DataEnumValue>()->key());
        }
        else if (object.is<ViewModelProperty>())
        {
            nameRow("viewModelProperty",object.as<ViewModelProperty>()->name());
            text("propertyType",viewModelPropertyName(type));
            if (type == ViewModelPropertyViewModel::typeKey)
            {
                auto id = object.as<ViewModelPropertyViewModel>()->viewModelReferenceId();
                if (id != kEmptyId) integer("viewModel",id);
            }
            else if (type == ViewModelPropertyEnumCustom::typeKey)
            {
                auto id = object.as<ViewModelPropertyEnumCustom>()->enumId();
                if (id != kEmptyId) integer("enumIndex",id);
            }
        }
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
    if (!RuntimeHeader::read(reader,header) || reader.hasError())
        throw std::runtime_error("Invalid Rive header");
    if (header.majorVersion()!=7)
        throw std::runtime_error("Unsupported Rive format "+std::to_string(header.majorVersion())+"."+
                                 std::to_string(header.minorVersion())+"; expected major 7");

    Rows rows(header);
    std::set<int> unknown;
    while (!reader.reachedEnd())
    {
        // The official reader returns null for unknown object types. Peek with
        // its BinaryReader to report the type; the original reader consumes it.
        BinaryReader peek=reader;
        const int type=peek.readVarUintAs<int>();
        if (peek.hasError()) throw std::runtime_error("Invalid object type");
        bool malformed=false;
        std::unique_ptr<Core> object(readRuntimeObject(reader,header,malformed));
        if (malformed || reader.hasError())
            throw std::runtime_error("Malformed Rive object at byte "+
                                     std::to_string(reader.position()-bytes));
        if (object) rows.add(*object);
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
